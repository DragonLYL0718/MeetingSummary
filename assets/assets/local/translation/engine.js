// The host supplies verified model files and bundled assets. No network access
// is needed here. Each direction owns a worker and a separate Wasm heap.
(() => {
  'use strict';

  function runWorker() {
    const config = [
      'beam-size: 1',
      'normalize: 1.0',
      'word-penalty: 0',
      'max-length-break: 128',
      'mini-batch-words: 1024',
      'workspace: 128',
      'max-length-factor: 2.0',
      'skip-cost: true',
      'cpu-threads: 0',
      'quiet: true',
      'quiet-translation: true',
      'gemm-precision: int8shiftAlphaAll',
      'alignment: soft',
    ].join('\n');
    let engine, model, service;

    function inflate(name, compressed) {
      const match = /^(model|lex|vocab|srcvocab|trgvocab)\.(\d+)\.zst$/.exec(name);
      if (!match) throw new Error('Unknown translation resource.');
      const role = match[1], length = Number(match[2]);
      if (!length || length > 100_000_000) throw new Error('Invalid resource length.');
      const buffer = new engine.AlignedMemory(length, role === 'model' ? 256 : 64);
      // Decode into the final aligned region rather than holding an extra copy
      // of all uncompressed weights in the worker.
      const view = buffer.getByteArrayView();
      let offset = 0;
      const inflater = new fzstd.Decompress(chunk => {
        view.set(chunk, offset);
        offset += chunk.length;
      });
      inflater.push(compressed, true);
      if (offset !== length) throw new Error('Truncated translation resource.');
      return [role, buffer];
    }

    async function initialize({ source, target, files, wasmBinary }) {
      engine = await new Promise((resolve, reject) => {
        const module = loadBergamot({
          wasmBinary,
          INITIAL_MEMORY: 40 * 1024 * 1024,
          print() {},
          printErr() {},
          onAbort() { reject(new Error('Cannot initialize Bergamot.')); },
          onRuntimeInitialized() { queueMicrotask(() => resolve(module)); },
        });
      });
      const parts = Object.fromEntries(Object.entries(files).map(([name, file]) => inflate(name, file)));
      if (!parts.model || !parts.lex || !(parts.vocab || (parts.srcvocab && parts.trgvocab))) {
        throw new Error('Missing translation files.');
      }
      const vocabs = new engine.AlignedMemoryList();
      for (const vocab of (parts.vocab ? [parts.vocab] : [parts.srcvocab, parts.trgvocab])) {
        vocabs.push_back(vocab);
      }
      const language = code => code === 'zh' ? 'zh-Hans' : code;
      model = new engine.TranslationModel(language(source), language(target), config,
        parts.model, parts.lex, vocabs, null);
      service = new engine.BlockingService({ cacheSize: 0 });
    }

    function translate(text) {
      if (!text.trim()) return text;
      const messages = new engine.VectorString();
      const options = new engine.VectorResponseOptions();
      let responses, response;
      try {
        messages.push_back(text);
        options.push_back({ qualityScores: false, alignment: true, html: false });
        responses = service.translate(model, messages, options);
        response = responses.get(0);
        return response.getTranslatedText();
      } finally {
        response?.delete();
        responses?.delete();
        messages.delete();
        options.delete();
      }
    }

    self.onmessage = async ({ data }) => {
      try {
        if (data.setup) await initialize(data.setup);
        const result = data.setup ? null : translate(data.text);
        self.postMessage({ id: data.id, result });
      } catch (error) {
        self.postMessage({ id: data.id, error: String(error) });
      }
    };
  }

  async function open({ source, target, files, assets }) {
    for (const key of ['engine.wasm', 'bergamot.js', 'fzstd.js']) {
      if (!assets[key]?.byteLength) throw new Error('Missing translation asset: ' + key);
    }
    const script = new Blob([
      assets['bergamot.js'], '\n', assets['fzstd.js'], '\n;(', runWorker.toString(), ')();',
    ], { type: 'text/javascript' });
    const url = URL.createObjectURL(script);
    let worker;
    const pending = new Map();
    let nextId = 0;

    function close(reason) {
      worker?.terminate();
      worker = null;
      for (const { reject } of pending.values()) reject(reason);
      pending.clear();
    }

    function request(payload) {
      return new Promise((resolve, reject) => {
        if (!worker) throw new Error('Translation worker is closed.');
        const id = nextId++;
        worker.postMessage({ ...payload, id });
        pending.set(id, { resolve, reject });
      });
    }

    try {
      worker = new Worker(url);
      worker.onerror = () => close(new Error('Translation worker failed.'));
      worker.onmessageerror = () => close(new Error('Invalid translation worker message.'));
      worker.onmessage = ({ data }) => {
        const call = pending.get(data.id);
        if (!call) return;
        pending.delete(data.id);
        if (data.error) call.reject(new Error(data.error));
        else call.resolve(data.result);
      };
      await request({ setup: { source, target, files, wasmBinary: assets['engine.wasm'] } });
      return {
        translate(text) { return request({ text }); },
        dispose() { close(new Error('Translation worker disposed.')); },
      };
    } catch (error) {
      close(error);
      throw error;
    } finally {
      URL.revokeObjectURL(url);
    }
  }

  globalThis.localTranslation = { open };
})();
