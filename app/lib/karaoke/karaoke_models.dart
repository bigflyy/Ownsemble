/// The model the karaoke export uses to take the voice out on the CPU
/// (plan 11 D1d; user 2026-11-28: "for cpu we can use small models"):
/// UVR-MDX-NET Inst HQ 4, fetched from UVR's own model repository like Kim
/// Vocal 2, with its size and SHA-256 written here, never taken from the
/// server.
library;

import 'dart:io';

import '../lyrics/fit_model.dart';
import '../lyrics/model_bundle.dart';

/// The model file's name inside the bundle folder.
const instHq4FileName = 'UVR-MDX-NET-Inst_HQ_4.onnx';

final karaokeInstBundle = ModelBundle(
  name: 'karaoke-inst',
  version: 1,
  files: [
    ModelFile(
      url: Uri.parse(
        'https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/UVR-MDX-NET-Inst_HQ_4.onnx',
      ),
      bytes: 59074342,
      sha256:
          '3c4b5b9b05090fdf238f38ba5046813982d50e2a652e9cb3324ea79720c3c9c8',
      fileName: instHq4FileName,
    ),
  ],
  notices: karaokeInstNotice,
);

/// The Best voice remover's graph inside its bundle folder (plan 11 D1e),
/// for this platform: Linux has the copy rewritten for WebGPU.
String get melBandFileName =>
    Platform.isWindows ? melBandWindowsFileName : melBandLinuxFileName;

const melBandWindowsFileName = 'melband-roformer-instvoc-duality-v2-4s.onnx';

/// The same graph with its 60-way Split as one Slice per output, which
/// WebGPU runs (plan 23 C4e; same weights, the same output on the CPU).
const melBandLinuxFileName =
    'melband-roformer-instvoc-duality-v2-4s-slices.onnx';

/// The Best voice remover of this platform.
ModelBundle get karaokeBestBundle =>
    Platform.isWindows ? karaokeBestBundleWindows : karaokeBestBundleLinux;

/// Unwa's Mel-Band RoFormer InstVoc Duality V2, the network between the
/// STFT and its inverse for 4 s chunks, exported to ONNX by
/// experiments/karaoke/melband_onnx.py (plan 11 A5) and published in
/// Ownsemble's own release (user 2026-11-29: "Yes, upload it publicly").
final karaokeBestBundleWindows = ModelBundle(
  name: 'karaoke-best',
  version: 1,
  files: [
    ModelFile(
      url: Uri.parse(
        'https://github.com/bigflyy/Ownsemble/releases/download/voice-remover-1/$melBandWindowsFileName',
      ),
      bytes: 947625440,
      sha256:
          '8af75e660a72809fe495741b26e52223d33685f947d80757606c32fa69b8aa07',
      fileName: melBandWindowsFileName,
    ),
  ],
  notices: karaokeBestNotice,
);

/// The Best voice remover on Linux (plan 23 C4e; owner, session 133:
/// "Publish the rewritten model"): the WebGPU copy from voice-remover-2.
final karaokeBestBundleLinux = ModelBundle(
  name: 'karaoke-best',
  version: 1,
  files: [
    ModelFile(
      url: Uri.parse(
        'https://github.com/bigflyy/Ownsemble/releases/download/voice-remover-2/$melBandLinuxFileName',
      ),
      bytes: 947664332,
      sha256:
          'b2aba484486a6ad94f400d0fec3de56ddcf93d63995ea2acaa804f491dee6e94',
      fileName: melBandLinuxFileName,
    ),
  ],
  notices: karaokeBestLinuxNotice,
);

/// What the app says about the Best voice remover (also in its licence
/// notices).
const karaokeBestNotice = r'''
Ownsemble karaoke video export: the Best voice remover

melband-roformer-instvoc-duality-v2-4s.onnx
  Mel-Band RoFormer "InstVoc Duality V2" by Unwa
  (https://huggingface.co/pcunwa/Mel-Band-Roformer-InstVoc-Duality,
  melband_roformer_instvox_duality_v2.ckpt). Converted by Ownsemble: the
  network between the STFT and its inverse, for 4 s chunks, with only
  the instrumental mask kept, exported to ONNX (opset 17, float32) by
  experiments/karaoke/melband_onnx.py in the Ownsemble repository. The
  model's page states no licence; all rights stay with its author.
  Published in Ownsemble's release voice-remover-1 for use in the app.
''';

/// The Linux copy's notice: the same model, one change for WebGPU.
const karaokeBestLinuxNotice = r'''
Ownsemble karaoke video export: the Best voice remover

melband-roformer-instvoc-duality-v2-4s-slices.onnx
  Mel-Band RoFormer "InstVoc Duality V2" by Unwa
  (https://huggingface.co/pcunwa/Mel-Band-Roformer-InstVoc-Duality,
  melband_roformer_instvox_duality_v2.ckpt). Converted by Ownsemble: the
  network between the STFT and its inverse, for 4 s chunks, with only
  the instrumental mask kept, exported to ONNX (opset 17, float32) by
  experiments/karaoke/melband_onnx.py in the Ownsemble repository; for
  WebGPU each Split with more than 8 outputs replaced by one Slice per
  output (split_to_slices.py in the release), same weights. The model's
  page states no licence; all rights stay with its author.
  Published in Ownsemble's release voice-remover-2 for use in the app.
''';

/// What the app says about the model (also in its licence notices).
const karaokeInstNotice = r'''
Ownsemble karaoke video export: the voice remover

UVR-MDX-NET-Inst_HQ_4.onnx
  MDX-Net instrumental model "Inst HQ 4" from Ultimate Vocal Remover (UVR,
  https://github.com/Anjok07/ultimatevocalremovergui).
  Downloaded from UVR's own model repository:
  https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/UVR-MDX-NET-Inst_HQ_4.onnx
  No licence is stated for these weights. Ownsemble does not redistribute
  them: the app fetches this file from that address for your own use.
''';
