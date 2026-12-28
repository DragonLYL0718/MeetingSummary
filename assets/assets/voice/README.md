# Speaker embedding model

This directory includes the bilingual Mandarin and English [CAM++ model](https://modelscope.cn/models/iic/speech_campplus_sv_zh_en_16k-common_advanced) from [3D-Speaker](https://github.com/alibaba-damo-academy/3D-Speaker). See [CAM++](https://arxiv.org/abs/2303.00332) by Hui Wang, Siqi Zheng, Yafeng Chen, Luyao Cheng and Qian Chen. The model card specifies the [Apache License 2.0](LICENSE).

`campplus.onnx` is an unmodified copy of the [sherpa-onnx ONNX export](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models). To verify or refresh the packaged model, run these commands from this directory.

```sh
curl -fL 'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx' -o campplus.onnx
echo '53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b  campplus.onnx' | shasum -a 256 -c -
```

The app runs inference locally on 16 kHz mono audio. When replacing the model or changing feature extraction, update `voiceModelId` to keep embeddings from incompatible versions separate.
