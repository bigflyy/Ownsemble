/// The files "Hear the words" downloads on first use (plan 10 I2a; user
/// 2026-11-24, session 51: "upload everything in ownsemble except kim for
/// now"). Sizes and SHA-256 are written here, in the app, never taken
/// from the server.
///
/// Generated from the research copies (.local/v2-tools/stt-models,
/// sep-models) and GigaAmTranscriber's whisper.cpp build record; each
/// DLL's size and hash equal that record's.
library;

import 'dart:io';

import 'fit_model.dart';
import 'model_bundle.dart';

/// Ownsemble's release that holds the files no one else publishes.
const sttReleaseBase =
    'https://github.com/bigflyy/Ownsemble/releases/download/stt-models-1/';

Uri _release(String asset) => Uri.parse('$sttReleaseBase$asset');

/// The release with the GPU files (plan 10 I2i; user 2026-11-26, session
/// 60: "Ownsemble release (Recommended)").
const sttGpuReleaseBase =
    'https://github.com/bigflyy/Ownsemble/releases/download/stt-models-2/';

Uri _gpuRelease(String asset) => Uri.parse('$sttGpuReleaseBase$asset');

/// The release with the Linux builds of whisper.cpp (plan 23 C4c; owner,
/// session 133: "Yes, publish stt-models-3").
const sttLinuxReleaseBase =
    'https://github.com/bigflyy/Ownsemble/releases/download/stt-models-3/';

Uri _linuxRelease(String asset) => Uri.parse('$sttLinuxReleaseBase$asset');

/// The release with the Linux GPU files (plan 23 C4e; owner, session 133:
/// "Publish the rewritten model").
const linuxGpuReleaseBase =
    'https://github.com/bigflyy/Ownsemble/releases/download/voice-remover-2/';

Uri _linuxGpuRelease(String asset) => Uri.parse('$linuxGpuReleaseBase$asset');

/// Room a job needs besides the models: the song decoded and its vocals
/// kept between stages (a 6 min song: about 130 MB as 44.1 kHz stereo
/// floats, 23 MB as 16 kHz vocals).
const sttWorkingBytes = 300 * 1000 * 1000;

/// The setting that keeps the CPU thread count of every model, chosen once
/// per PC (plan 10 I2c: the words depend on it).
const sttThreadsSetting = 'stt.threads';

/// What every heard song needs: MDX-Net Kim Vocal 2 (vocals), Silero VAD
/// (where the singing is) and GigaAM v3 RNNT int8 (Russian words, and the
/// confidence that says whether the song is Russian).
final hearWordsBundle = ModelBundle(
  name: 'hear-words',
  version: 1,
  files: [
    ModelFile(
      url: Uri.parse(
        'https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/Kim_Vocal_2.onnx',
      ),
      bytes: 66759214,
      sha256:
          'ce74ef3b6a6024ce44211a07be9cf8bc6d87728cc852a68ab34eb8e58cde9c8b',
      fileName: 'Kim_Vocal_2.onnx',
    ),
    ModelFile(
      url: _release('silero_vad_scan.onnx'),
      bytes: 1289833,
      sha256:
          '6cb8421514828dcaa42ceea48766d4fa0caef035f15c8672d4ce9c105a64fd5d',
      fileName: 'silero_vad_scan.onnx',
    ),
    ModelFile(
      url: _release('v3_e2e_rnnt_int8.model.json'),
      bytes: 644,
      sha256:
          'acd812f672acc6234c830d5795d44e87ac4f5ef8fe4c72e3be430e815778e539',
      fileName: 'gigaam/model.json',
    ),
    ModelFile(
      url: _release('v3_e2e_rnnt_int8.vocab.json'),
      bytes: 12406,
      sha256:
          '260c932355adc98a7440d49887f72a2fca42256971ad07a4e91265e93859ff69',
      fileName: 'gigaam/vocab.json',
    ),
    ModelFile(
      url: _release('v3_e2e_rnnt_int8.head.npz'),
      bytes: 7307660,
      sha256:
          '6c9c5c0631be839a71ef07926ca2b7a90f14254d5db58cf30319267e1ea637a8',
      fileName: 'gigaam/head.npz',
    ),
    ModelFile(
      url: _release('v3_e2e_rnnt_int8.encoder.onnx'),
      bytes: 319791534,
      sha256:
          'd9ee90d6b4f3461cf457b8e497b3fdeee01083c1f70fae06b4d7ae6037f0a32f',
      fileName: 'gigaam/encoder.onnx',
    ),
  ],
  notices: r'''
Ownsemble "Hear the words": model files and their licences

Kim_Vocal_2.onnx
  MDX-Net vocal separation model "Kim Vocal 2" by Kimberley Jensen
  (KimberleyJSN), as distributed with Ultimate Vocal Remover (UVR).
  Downloaded from UVR's own model repository:
  https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/Kim_Vocal_2.onnx
  No licence is stated for these weights. Ownsemble does not redistribute
  them: the app fetches this file from that address for your own use.

silero_vad_scan.onnx
  Silero VAD 6.2.1 (https://github.com/snakers4/silero-vad), MIT licence,
  Copyright (c) 2020-present Silero Team. The unchanged 16 kHz model wrapped
  in an ONNX Scan loop by GigaAM Transcriber's tools/make_silero_scan.py.
  From https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-1

gigaam/encoder.onnx, gigaam/head.npz, gigaam/vocab.json, gigaam/model.json
  GigaAM v3 end-to-end RNNT (https://github.com/salute-developers/GigaAM),
  MIT licence, Copyright (c) 2024 GigaChat Team. Exported to ONNX by GigaAM
  Transcriber's tools/export_models.py; the encoder's MatMul weights
  quantized to int8 by Ownsemble's experiments/f2-timing/quantize_gigaam.py.
  From https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-1

MIT licence text (Silero VAD, GigaAM):
  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the
  "Software"), to deal in the Software without restriction, including
  without limitation the rights to use, copy, modify, merge, publish,
  distribute, sublicense, and/or sell copies of the Software, and to permit
  persons to whom the Software is furnished to do so, subject to the
  following conditions: The above copyright notice and this permission
  notice shall be included in all copies or substantial portions of the
  Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
  EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
  MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN
  NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
  DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
  OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
  USE OR OTHER DEALINGS IN THE SOFTWARE.
''',
);

/// Whisper large-v3-turbo for songs GigaAM is not sure of, with the
/// whisper.cpp 1.9.5 CPU libraries it runs on (no Vulkan: CPU only), for
/// this platform: the same folder and model on both, the libraries of the
/// platform's own build (plan 23 C4c).
ModelBundle get whisperBundle =>
    Platform.isWindows ? whisperBundleWindows : whisperBundleLinux;

/// The model file of both platforms' Whisper bundles.
final _whisperModel = ModelFile(
  url: _release('ggml-large-v3-turbo-q5_0.bin'),
  bytes: 574041195,
  sha256: '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2',
  fileName: 'ggml-large-v3-turbo-q5_0.bin',
  mirrors: [
    Uri.parse(
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin',
    ),
  ],
);

/// whisper.cpp's licence, the same file in both platforms' builds.
final _whisperLicence = ModelFile(
  url: _release('whisper.cpp-1.9.5.LICENSE.txt'),
  bytes: 1078,
  sha256: '94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d',
  fileName: 'whisper.cpp/LICENSE.txt',
);

/// The Whisper bundle on Windows (whisper.cpp's DLLs, stt-models-1).
final whisperBundleWindows = ModelBundle(
  name: 'whisper-turbo',
  version: 1,
  files: [
    _whisperModel,
    _whisperLicence,
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-base.dll'),
      bytes: 674304,
      sha256:
          'eb7b4b3dea5818b42df25848f380ab63cdc0ce650c6cf514bb7ee25ba4615c7b',
      fileName: 'whisper.cpp/ggml-base.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-alderlake.dll'),
      bytes: 1006080,
      sha256:
          '83bda326ca8a60dddb134af5c871202abbe50278796eaba02c32bcd3651ae9d8',
      fileName: 'whisper.cpp/ggml-cpu-alderlake.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-cannonlake.dll'),
      bytes: 1048576,
      sha256:
          '9cbdce34eb067c48acc3f7ad753ce4b1930dc2aca366f9812f5a741d43512b83',
      fileName: 'whisper.cpp/ggml-cpu-cannonlake.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-cascadelake.dll'),
      bytes: 1047040,
      sha256:
          'f8e14a8a953ce3d6b63fb168d2e4d7eaf2cd030ebd736bd8155626ac7417bddc',
      fileName: 'whisper.cpp/ggml-cpu-cascadelake.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-haswell.dll'),
      bytes: 1007104,
      sha256:
          '66c66abed7650c03d147db8565344caa4901a6e00129df13dd9d7aecfd609438',
      fileName: 'whisper.cpp/ggml-cpu-haswell.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-icelake.dll'),
      bytes: 1047040,
      sha256:
          'c2328cf573ecaae505ed430d58fdcfde5ea19b16192140197069e652b9003e3a',
      fileName: 'whisper.cpp/ggml-cpu-icelake.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-sandybridge.dll'),
      bytes: 1002496,
      sha256:
          '6d0b12c5ea09cbae727a8657bc34c1af49b2fdfb3fc100ba63c57dae6e657d8c',
      fileName: 'whisper.cpp/ggml-cpu-sandybridge.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-skylakex.dll'),
      bytes: 1048576,
      sha256:
          'ae4cbfc1716a230f039d51e11eb7ee987e9066975432b1b03f255f1ece761d35',
      fileName: 'whisper.cpp/ggml-cpu-skylakex.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-sse42.dll'),
      bytes: 839680,
      sha256:
          '1130ea7410bae80d55063cb8b3270beff5d1eafa17ba2e902e96b985a8c751b5',
      fileName: 'whisper.cpp/ggml-cpu-sse42.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml-cpu-x64.dll'),
      bytes: 840704,
      sha256:
          '38a7153e60e12c6f61dd7e4eecf789536293f547d46110e89d4a0dbfb6554a56',
      fileName: 'whisper.cpp/ggml-cpu-x64.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.ggml.dll'),
      bytes: 61440,
      sha256:
          'bc1d2c5f5e0e3cfe275535249eca34b74ebea8e3d702a6761078e5dc634ee053',
      fileName: 'whisper.cpp/ggml.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.whisper.dll'),
      bytes: 1312768,
      sha256:
          'af0ba171c462b543ce9797a8571b5d6617fb2708d3fc00e3f2ed6014d363c792',
      fileName: 'whisper.cpp/whisper.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.build-info.json'),
      bytes: 2807,
      sha256:
          '82206a7f0f3a5e5c4158cf3e6762f26267e358a2df6946e450704152c9d0d6a4',
      fileName: 'whisper.cpp/build-info.json',
    ),
  ],
  notices: r'''
Ownsemble "Hear the words": Whisper files and their licences

ggml-large-v3-turbo-q5_0.bin
  OpenAI Whisper large-v3-turbo, MIT licence, Copyright (c) 2022 OpenAI;
  the q5_0 ggml conversion published by the whisper.cpp project
  (https://huggingface.co/ggerganov/whisper.cpp, commit
  5359861c739e955e79d9a303bcbc70fb988958b1). From
  https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-1, with
  Hugging Face as the second address.

whisper.cpp/*.dll, whisper.cpp/LICENSE.txt, whisper.cpp/build-info.json
  whisper.cpp 1.9.5 and ggml (https://github.com/ggml-org/whisper.cpp), MIT
  licence (whisper.cpp/LICENSE.txt), Copyright (c) 2023-2026 The ggml
  authors. Built for Windows x64 (CPU backends only) by GigaAM
  Transcriber's tools/build_whisper_cpp.py from the v1.9.5 source with one
  patch, "one-encoder-pass-auto-language"; build-info.json records the
  source, options and every file's SHA-256.
  From https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-1
''',
);

/// The Whisper bundle on Linux x64 (plan 23 C4c): the same model and
/// folder, whisper.cpp's Linux libraries under their SONAMEs (stt-models-3).
final whisperBundleLinux = ModelBundle(
  name: 'whisper-turbo',
  version: 1,
  files: [
    _whisperModel,
    _whisperLicence,
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-base.so.0'),
      bytes: 946672,
      sha256:
          '1c59d048629bffb79341c3edfbefefa922432243b03e83a97a8972bf3e841e00',
      fileName: 'whisper.cpp/libggml-base.so.0',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-alderlake.so'),
      bytes: 1295560,
      sha256:
          'ba1fee0c22bccf84529523ffc1e22f10719f865e474288fa642b3f469803cefc',
      fileName: 'whisper.cpp/libggml-cpu-alderlake.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-cannonlake.so'),
      bytes: 1475896,
      sha256:
          'e3f9d6b74a413a4cc98ed000566cd7d171eedc6823d7f684db258672905edc3e',
      fileName: 'whisper.cpp/libggml-cpu-cannonlake.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-cascadelake.so'),
      bytes: 1479696,
      sha256:
          '7fdaeb473b44e671798324f577c7fcd21e7869bf944abbb636031acafee7306c',
      fileName: 'whisper.cpp/libggml-cpu-cascadelake.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-cooperlake.so'),
      bytes: 1479696,
      sha256:
          'f442fc6946109b7cf25f4587dea4a49d668992e0f16ade2bb227ec3e7a473813',
      fileName: 'whisper.cpp/libggml-cpu-cooperlake.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-haswell.so'),
      bytes: 1299656,
      sha256:
          '6f3693120354c6467077149dfe182c7462bcd1661bd8d61afead8d1839e739e6',
      fileName: 'whisper.cpp/libggml-cpu-haswell.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-icelake.so'),
      bytes: 1479696,
      sha256:
          'c23623045b438d66588468ea1aff5e7f664c9a2625ef575e6a2a3b62bcc05b33',
      fileName: 'whisper.cpp/libggml-cpu-icelake.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-ivybridge.so'),
      bytes: 1224256,
      sha256:
          'dcd5857dc9bf9c380aad6cdaf0abe6dfa12fe98b8cda17631944db948c8d6699',
      fileName: 'whisper.cpp/libggml-cpu-ivybridge.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-piledriver.so'),
      bytes: 1220160,
      sha256:
          '084eacb62f02a6bde1eafa5e5443569025be035baf9454f267438f6772a437ed',
      fileName: 'whisper.cpp/libggml-cpu-piledriver.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-sandybridge.so'),
      bytes: 1228352,
      sha256:
          'ee79859edabe9d7bcac4687cc02a41a19fcbfceac14645a8ff584ec6a4ac2ff9',
      fileName: 'whisper.cpp/libggml-cpu-sandybridge.so',
    ),
    ModelFile(
      url: _linuxRelease(
        'whisper.cpp-1.9.5-linux.libggml-cpu-sapphirerapids.so',
      ),
      bytes: 1755480,
      sha256:
          '40d49c4998697d4f811dd2dfa68689504d8bb1b19670891e02bd4860b1357490',
      fileName: 'whisper.cpp/libggml-cpu-sapphirerapids.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-skylakex.so'),
      bytes: 1475896,
      sha256:
          '8253aad3377a4d054e757738a59d3d0b482e7db3b1b824dead2c04e5ba8ee6c4',
      fileName: 'whisper.cpp/libggml-cpu-skylakex.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-sse42.so'),
      bytes: 990008,
      sha256:
          'c1f170df10ff8a0851fcf53ec30135eeb732659058309f9a60dce20094f862e1',
      fileName: 'whisper.cpp/libggml-cpu-sse42.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-x64.so'),
      bytes: 990120,
      sha256:
          'ccaa70c3989eec3962eebfbea8a02464e3fea5d5095e904e861c4350007b06f4',
      fileName: 'whisper.cpp/libggml-cpu-x64.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-cpu-zen4.so'),
      bytes: 1479696,
      sha256:
          'a04ef118aa5abbcc01746989717ccafcd9b78cfbce9b604f450feca25e51eb1f',
      fileName: 'whisper.cpp/libggml-cpu-zen4.so',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml.so.0'),
      bytes: 60112,
      sha256:
          '68ecf47bf1cc550ebaf29d59e02a6bb30b10fb736c39ae4cd9b4b73228cd85d0',
      fileName: 'whisper.cpp/libggml.so.0',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libwhisper.so.1'),
      bytes: 636488,
      sha256:
          'b08324b8f53aaac250b25d4ef337b1df52dae2e119bae2d9288dfc5dfe7ab063',
      fileName: 'whisper.cpp/libwhisper.so.1',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.build-info.json'),
      bytes: 3510,
      sha256:
          'a039958f00e43f1c8e6975dbd3f7c5fcd03c72bb1f534091602ff054f417abb5',
      fileName: 'whisper.cpp/build-info.json',
    ),
  ],
  notices: r'''
Ownsemble "Hear the words": Whisper files and their licences

ggml-large-v3-turbo-q5_0.bin
  OpenAI Whisper large-v3-turbo, MIT licence, Copyright (c) 2022 OpenAI;
  the q5_0 ggml conversion published by the whisper.cpp project
  (https://huggingface.co/ggerganov/whisper.cpp, commit
  5359861c739e955e79d9a303bcbc70fb988958b1). From
  https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-1, with
  Hugging Face as the second address.

whisper.cpp/*.so*, whisper.cpp/LICENSE.txt, whisper.cpp/build-info.json
  whisper.cpp 1.9.5 and ggml (https://github.com/ggml-org/whisper.cpp), MIT
  licence (whisper.cpp/LICENSE.txt), Copyright (c) 2023-2026 The ggml
  authors. Built for Linux x64 (CPU backends; GCC, glibc 2.38 or newer) by
  GigaAM Transcriber's tools/build_whisper_cpp.py from the v1.9.5 source
  with one patch, "one-encoder-pass-auto-language"; build-info.json records
  the source, options and every file's SHA-256.
  From https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-3
  (the licence file from stt-models-1).
''',
);

/// What hearing on the GPU adds (plan 10 I2i; user 2026-11-26, session 60:
/// "Auto + CPU switch", "GPU too"): ONNX Runtime's DirectML build for the
/// separator and GigaAM, DirectML itself, and whisper.cpp's Vulkan backend
/// of the same 1.9.5 build as the Whisper bundle's CPU libraries.
ModelBundle get hearGpuBundle =>
    Platform.isWindows ? hearGpuBundleWindows : hearGpuBundleLinux;

/// The GPU bundle on Windows (stt-models-2).
final hearGpuBundleWindows = ModelBundle(
  name: 'hear-gpu',
  version: 1,
  files: [
    ModelFile(
      url: _gpuRelease('directml-1.24.4.onnxruntime.dll'),
      bytes: 17328152,
      sha256:
          'e7eedec6a6f26dc39dc948276a75ef6d2bee3fff944d874ceed0bbd3b97bff40',
      fileName: 'directml/onnxruntime.dll',
    ),
    ModelFile(
      url: _gpuRelease('directml-1.24.4.onnxruntime-LICENSE.txt'),
      bytes: 1094,
      sha256:
          'c250d6278f0b47a6439fb7592b08b58a55eb9f535aa49a1db63211c3f982b674',
      fileName: 'directml/onnxruntime-LICENSE.txt',
    ),
    ModelFile(
      url: _gpuRelease('directml-1.24.4.onnxruntime-ThirdPartyNotices.txt'),
      bytes: 331175,
      sha256:
          'fb0af774b4d7cffc5b9d046f2aaeade2f37df2f80abf8033c95dfffcc77a8866',
      fileName: 'directml/onnxruntime-ThirdPartyNotices.txt',
    ),
    ModelFile(
      url: _gpuRelease('DirectML-1.15.4.DirectML.dll'),
      bytes: 18527776,
      sha256:
          '9c9e6d822561c6c41b90e6994b3e8857cf1d66dbfb1e0c4c799c7c89b4e92da1',
      fileName: 'directml/DirectML.dll',
    ),
    ModelFile(
      url: _gpuRelease('DirectML-1.15.4.LICENSE.txt'),
      bytes: 10439,
      sha256:
          'a05138e3a085ff60a44881eedfa58dccb03ecc1d7b1f6ae888418e8c2fec4b8d',
      fileName: 'directml/DirectML-LICENSE.txt',
    ),
    ModelFile(
      url: _gpuRelease('DirectML-1.15.4.ThirdPartyNotices.txt'),
      bytes: 4577,
      sha256:
          '2c95795c13ff48a58b6ed916f37901c23d964b5d9d601af422f17ad2172e7950',
      fileName: 'directml/DirectML-ThirdPartyNotices.txt',
    ),
    ModelFile(
      url: _gpuRelease('whisper.cpp-1.9.5.ggml-vulkan.dll'),
      bytes: 45314048,
      sha256:
          'b21e70cc36a881a1e69244fb2e6015246d7a63db74da369487f2bad4273208ac',
      fileName: 'vulkan/ggml-vulkan.dll',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.LICENSE.txt'),
      bytes: 1078,
      sha256:
          '94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d',
      fileName: 'vulkan/LICENSE.txt',
    ),
  ],
  notices: r'''
Ownsemble "Hear the words": GPU files and their licences

directml/onnxruntime.dll, directml/onnxruntime-*.txt
  ONNX Runtime 1.24.4, DirectML build (NuGet Microsoft.ML.OnnxRuntime.DirectML
  1.24.4), MIT licence (directml/onnxruntime-LICENSE.txt), Copyright (c)
  Microsoft Corporation; third-party notices in
  directml/onnxruntime-ThirdPartyNotices.txt.

directml/DirectML.dll, directml/DirectML-*.txt
  DirectML 1.15.4 (NuGet Microsoft.AI.DirectML 1.15.4), Microsoft's DirectML
  licence (directml/DirectML-LICENSE.txt), distributed here as part of
  Ownsemble for use on Windows; third-party notices in
  directml/DirectML-ThirdPartyNotices.txt.

vulkan/ggml-vulkan.dll, vulkan/LICENSE.txt
  The Vulkan backend of whisper.cpp 1.9.5 and ggml
  (https://github.com/ggml-org/whisper.cpp), MIT licence (vulkan/LICENSE.txt),
  Copyright (c) 2023-2026 The ggml authors; from the same build as the
  Whisper bundle's CPU libraries (its build-info.json lists this file).

All from https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-2
(the licence file of whisper.cpp from stt-models-1).
''',
);

/// What hearing on the GPU adds on Linux (plan 23 C4e; owner, session 133:
/// "Try WebGPU first, CUDA if it fails"): ONNX Runtime's WebGPU plugin
/// provider for the separator and the karaoke voice removers (GigaAM stays
/// on the CPU), and whisper.cpp's Vulkan backend of the same 1.9.5 build as
/// the Linux Whisper bundle. Both reach any GPU with a Vulkan driver.
final hearGpuBundleLinux = ModelBundle(
  name: 'hear-gpu',
  version: 1,
  files: [
    ModelFile(
      url: _linuxGpuRelease(
        'onnxruntime-ep-webgpu-0.6.0.libonnxruntime_providers_webgpu.so',
      ),
      bytes: 17387560,
      sha256:
          '5b711b9dcececc2d08ffb33d3847df4c7d24804c2d1ff93aa26d2d11891c9916',
      fileName: 'webgpu/libonnxruntime_providers_webgpu.so',
    ),
    ModelFile(
      url: _linuxGpuRelease('onnxruntime-ep-webgpu-0.6.0.LICENSE.txt'),
      bytes: 1073,
      sha256:
          '2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c',
      fileName: 'webgpu/LICENSE.txt',
    ),
    ModelFile(
      url: _linuxGpuRelease(
        'onnxruntime-ep-webgpu-0.6.0.ThirdPartyNotices.txt',
      ),
      bytes: 334795,
      sha256:
          'd8696258afcf9df7827a5e01d6b6d55ee9b461b4e82020f5f48242deb9cc2270',
      fileName: 'webgpu/ThirdPartyNotices.txt',
    ),
    ModelFile(
      url: _linuxRelease('whisper.cpp-1.9.5-linux.libggml-vulkan.so'),
      bytes: 35372616,
      sha256:
          'e98d91a06a0a79dd6d5645bec4962c1d052f38f84b092436c19e2080af1ab850',
      fileName: 'vulkan/libggml-vulkan.so',
    ),
    ModelFile(
      url: _release('whisper.cpp-1.9.5.LICENSE.txt'),
      bytes: 1078,
      sha256:
          '94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d',
      fileName: 'vulkan/LICENSE.txt',
    ),
  ],
  notices: r'''
Ownsemble "Hear the words" and karaoke: GPU files for Linux and their licences

webgpu/libonnxruntime_providers_webgpu.so, webgpu/LICENSE.txt,
webgpu/ThirdPartyNotices.txt
  ONNX Runtime's WebGPU plugin provider 0.6.0, unchanged from Microsoft's
  package onnxruntime-ep-webgpu 0.6.0 (PyPI, manylinux_2_28 x86_64), MIT
  licence (webgpu/LICENSE.txt), Copyright (c) Microsoft Corporation; Dawn
  and the other third-party notices in webgpu/ThirdPartyNotices.txt.
  From https://github.com/bigflyy/Ownsemble/releases/tag/voice-remover-2

vulkan/libggml-vulkan.so, vulkan/LICENSE.txt
  The Vulkan backend of whisper.cpp 1.9.5 and ggml
  (https://github.com/ggml-org/whisper.cpp), MIT licence (vulkan/LICENSE.txt),
  Copyright (c) 2023-2026 The ggml authors; from the same Linux build as the
  Whisper bundle's CPU libraries (its build-info.json lists this file).
  From https://github.com/bigflyy/Ownsemble/releases/tag/stt-models-3
''',
);
