// One session per model. The executable assets ship with the app. Only data
// files are supplied by the download manager, and neither worker needs a URL.
globalThis.createMeetingModel = function (notify) {
  'use strict';
  let files = {}, assets = {}, engine, closed = false;
  const send = message => !closed && notify(JSON.stringify(message));
  const sync = async message => {
    const request = JSON.parse(message);
    const { method, value } = request;
    if (closed) throw Error('Runtime closed');
    if (method === 'open') {
      const module = value.target ? globalThis.localTranslation : globalThis.localSpeech;
      const pending = module.open({
        ...value, files, assets,
        interim: text => send({ text }),
        final: (text, start, end) => send({ text, start, end }),
        error: () => send({ failed: true })
      });
      files = assets = null;
      engine = await pending;
      if (closed) engine.dispose();
    } else if (method === 'finish') {
      await engine.finish();
    } else if (method === 'translate') {
      return await engine.translate(value);
    } else throw Error('Unknown request');
    return '';
  };
  function decode(base64) {
    const str = atob(base64), bytes = new Uint8Array(str.length);
    for (let i = 0; i < str.length; ++i) bytes[i] = str.charCodeAt(i);
    return bytes;
  }
  return {
    supply(name, asset, bytes) { (asset ? assets : files)[name] = bytes; },
    chunk(name, asset, length, offset, base64) {
      const resources = asset ? assets : files;
      if (offset === 0) resources[name] = new Uint8Array(length);
      resources[name].set(decode(base64), offset);
    },
    request: sync,
    feed(bytes) {
      if (!closed) {
        if (typeof bytes === 'string') bytes = decode(bytes);
        engine.push(new Int16Array(bytes.buffer, bytes.byteOffset, bytes.byteLength / 2));
      }
    },
    dispose() {
      closed = true;
      files = assets = null;
      if (engine) engine.dispose();
    }
  };
};
