/// A length or a place in a song as a clock: "4:05", and "1:04:01" from
/// one hour up (a VK upload may list an hour or more: a mix, an audiobook,
/// or a wrong length its uploader gave it).
String clockText(int seconds) {
  if (seconds < 0) seconds = 0;
  final ss = (seconds % 60).toString().padLeft(2, '0');
  if (seconds < 3600) return '${seconds ~/ 60}:$ss';
  final mm = (seconds % 3600 ~/ 60).toString().padLeft(2, '0');
  return '${seconds ~/ 3600}:$mm:$ss';
}
