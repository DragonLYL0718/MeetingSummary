# Web voice inference

`encoder.js` runs the app's packaged CAM++ model in a dedicated worker using local [ONNX Runtime Web 1.23.2](https://www.npmjs.com/package/onnxruntime-web/v/1.23.2). The sherpa-onnx Flutter 2.0.4 Web package does not expose speaker embeddings. Its native [feature configuration](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/sherpa-onnx/csrc/features.h) and [preprocessing](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/sherpa-onnx/csrc/speaker-embedding-extractor-general-impl.h) define the parameters used by the worker.

The three `ort*` files come from the npm package. One blank line in the module has its trailing spaces removed. The [license](LICENSE) and [third-party notices](ThirdPartyNotices.txt) come from the matching [Microsoft release](https://github.com/microsoft/onnxruntime/tree/v1.23.2). To refresh the files from this directory, verify the package against the npm registry integrity value before extracting it.

```sh
set -e
archive="$(mktemp)"
curl -fL https://registry.npmjs.org/onnxruntime-web/-/onnxruntime-web-1.23.2.tgz -o "$archive"
test "$(openssl dgst -sha512 -binary "$archive" | openssl base64 -A)" = 'T09JUtMn+CZLk3mFwqiH0lgQf+4S7+oYHHtk6uhaYAAJI95bTcKi5bOOZYwORXfS/RLZCjDDEXGWIuOCAFlEjg=='
tar -xzf "$archive" --strip-components 2 package/dist/ort.wasm.min.js package/dist/ort-wasm-simd-threaded.mjs package/dist/ort-wasm-simd-threaded.wasm
perl -pi -e 's/ +$//' ort-wasm-simd-threaded.mjs
```
