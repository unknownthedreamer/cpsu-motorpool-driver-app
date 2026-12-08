// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;

final _audio = html.AudioElement(
  Uri.parse(
    html.document.baseUri ?? Uri.base.toString(),
  ).resolve('assets/assets/audio/mixkit-elevator-tone-2863.wav').toString(),
)..preload = 'auto';

Future<void> playNotificationAudio(double volume) async {
  _audio.currentTime = 0;
  _audio.volume = volume;
  await _audio.play();
}
