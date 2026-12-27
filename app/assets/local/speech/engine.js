// Vosk runs in a dedicated worker. Only bundled scripts become executable.
// Model ZIPs are verified by the app and opened in the worker's private MEMFS.
(() => {
  'use strict';

  function speechWorker() {
    let vosk, model, recognizer, buffer;
    let previous = '', samples = 0, lastEnd = 0, failed = false;
    const chunk = 1600;

    function mount(zip) {
      let total = 0;
      const files = fflate.unzipSync(zip, {
        filter({ name, originalSize }) {
          if (name.endsWith('/') || name.startsWith('__MACOSX/')) return false;
          total += originalSize;
          if (total > 1024 ** 3 || name.includes('\\') ||
              name.split('/').some(part => !part || part === '.' || part === '..')) {
            throw new Error('Invalid Vosk model archive');
          }
          return true;
        },
      });
      const names = Object.keys(files);
      // Both layouts occur in the Vosk catalog. Legacy models keep final.mdl
      // at the root, while newer packages use am/, conf/ and graph/.
      const acoustic = names.find(path => /(^|\/)final\.mdl$/.test(path));
      if (!acoustic) throw new Error('Missing Vosk acoustic model');
      const base = acoustic.replace(/(am\/)?final\.mdl$/, '');
      vosk.FS.mkdir('/model');
      const paths = [];
      for (const name of names) {
        if (!name.startsWith(base)) continue;
        const path = '/model/' + name.slice(base.length);
        vosk.FS.mkdirTree(path.slice(0, path.lastIndexOf('/')));
        vosk.FS.writeFile(path, files[name], { canOwn: true });
        paths.push(path);
      }
      return paths;
    }

    // Vosk separates dictionary tokens with ASCII spaces, including those in
    // Chinese and Japanese sentences. Preserve actual inter-word spaces.
    function transcript(text) {
      return text.trim().replace(/([\u3040-\u30ff\u3400-\u9fff]) +(?=[\u3040-\u30ff\u3400-\u9fff])/g, '$1');
    }

    function publish(json) {
      const { text, result } = JSON.parse(json);
      if (text?.trim()) {
        const first = result?.[0]?.start;
        const last = result?.[result.length - 1]?.end;
        const start = Number.isFinite(first) ? Math.round(first * 1000) : lastEnd;
        lastEnd = Number.isFinite(last) ? Math.round(last * 1000) : Math.round(samples / 16);
        postMessage({ type: 'final', text: transcript(text), start, end: lastEnd });
      } else if (previous) {
        postMessage({ type: 'interim', text: '' });
      }
      previous = '';
    }

    function feed(pcm) {
      // Vosk Browser expects signed 16-bit amplitudes stored as floats.
      for (let offset = 0; offset < pcm.length; offset += chunk) {
        const part = pcm.subarray(offset, offset + chunk);
        vosk.HEAPF32.set(part, buffer / 4);
        samples += part.length;
        if (recognizer.AcceptWaveform(buffer, part.length)) {
          publish(recognizer.Result());
        } else {
          const partial = transcript(JSON.parse(recognizer.PartialResult()).partial || '');
          if (partial !== previous) {
            previous = partial;
            postMessage({ type: 'interim', text: partial });
          }
        }
      }
    }

    self.onmessage = async ({ data }) => {
      if (failed) return;
      try {
        if (data.type === 'open') {
          vosk = await LoadVosk({ wasmBinary: data.wasm });
          vosk.SetLogLevel(-1);
          const paths = mount(data.zip);
          data.zip = null;
          model = new vosk.Model('/model');
          recognizer = new vosk.Recognizer(model, 16000);
          // Vosk has loaded the graph into its heap. Release the uncompressed
          // model files so they do not occupy memory for the entire meeting.
          for (const path of paths) vosk.FS.unlink(path);
          recognizer.SetWords(true);
          buffer = vosk._malloc(chunk * 4);
          if (!buffer) throw new Error('Cannot allocate Vosk audio buffer');
          postMessage({ type: 'ready' });
        } else if (data.type === 'push') {
          feed(data.pcm);
        } else if (data.type === 'finish') {
          publish(recognizer.FinalResult());
          postMessage({ type: 'done' });
        }
      } catch (exception) {
        failed = true;
        postMessage({ type: 'error', message: String(exception) });
      }
    };
  }

  async function open({ files, assets, interim, final, error }) {
    const zip = files['model.zip'];
    const wasm = assets['vosk.wasm'];
    if (!zip?.length || !wasm?.length || !assets['vosk.js']?.length || !assets['fflate.js']?.length) {
      throw new Error('Incomplete Vosk assets');
    }
    const url = URL.createObjectURL(new Blob([
      assets['fflate.js'], '\n;', assets['vosk.js'], '\n;(', speechWorker.toString(), ')();',
    ], { type: 'application/javascript' }));
    let worker;

    let stopped = false, ready = false, finished;
    let resolvePending, rejectPending, timer;

    function waitForWorker() {
      return new Promise((resolve, reject) => {
        resolvePending = resolve;
        rejectPending = reject;
        timer = setTimeout(() => fail('Vosk worker timed out'), 90000);
      });
    }

    function dispose() {
      if (stopped) return;
      stopped = true;
      clearTimeout(timer);
      worker?.terminate();
      resolvePending();
    }

    function fail(message) {
      if (stopped) return;
      if (!ready || finished) rejectPending(new Error(message));
      dispose();
      if (ready && !finished) error(message);
    }

    function receive({ data }) {
      if (stopped) return;
      switch (data.type) {
        case 'ready':
          ready = true;
          clearTimeout(timer);
          resolvePending();
          break;
        case 'interim': interim(data.text); break;
        case 'final': final(data.text, data.start, data.end); break;
        case 'error': fail(data.message); break;
        case 'done': dispose(); break;
      }
    }
    const opening = waitForWorker();
    try {
      worker = new Worker(url);
      worker.onerror = event => fail(event.message || 'Vosk worker failed');
      worker.onmessageerror = () => fail('Vosk worker message failed');
      worker.onmessage = receive;
      // The caller supplies a disposable model byte array, separate from
      // persistent storage. Transfer ownership instead of copying large ZIPs.
      worker.postMessage({ type: 'open', wasm, zip }, [zip.buffer]);
      await opening;
    } catch (exception) {
      dispose();
      throw exception;
    } finally {
      URL.revokeObjectURL(url);
    }

    return {
      push(pcm) {
        if (!stopped && !finished && pcm.length) worker.postMessage({ type: 'push', pcm });
      },
      finish() {
        if (stopped) return Promise.resolve();
        if (!finished) {
          finished = waitForWorker();
          worker.postMessage({ type: 'finish' });
        }
        return finished;
      },
      dispose,
    };
  }
  globalThis.localSpeech = { open };
})();
