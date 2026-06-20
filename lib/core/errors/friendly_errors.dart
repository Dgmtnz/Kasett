import 'dart:io';

/// Translates low-level exceptions into human-readable Spanish messages
/// that hint at the likely cause and remediation.
String friendlyErrorMessage(Object error) {
  final msg = error.toString().toLowerCase();
  if (error is SocketException ||
      msg.contains('socketexception') ||
      msg.contains('failed host lookup') ||
      msg.contains('network is unreachable')) {
    return 'Sin conexión a internet. Revisa tu WiFi o datos móviles.';
  }
  if (msg.contains('age restricted') ||
      msg.contains('age-restricted') ||
      msg.contains('sign in to confirm your age') ||
      msg.contains('videorequirespurchaseexception')) {
    return 'YouTube pide iniciar sesión para este vídeo (edad/membresía/compra).';
  }
  if (msg.contains("video is private") ||
      msg.contains('is private') ||
      msg.contains('privacystatusunavailable')) {
    return 'Este vídeo es privado.';
  }
  if (msg.contains('region') && msg.contains('block')) {
    return 'Este vídeo está bloqueado en tu región.';
  }
  if (msg.contains('does not contain any playable streams') ||
      msg.contains('has no available streams') ||
      msg.contains('no audio-only streams')) {
    return 'No se pudo obtener ningún stream reproducible. Prueba con otra canción; si persiste, YouTube pudo cambiar su API.';
  }
  if (msg.contains('could not decipher') ||
      msg.contains('n-param') ||
      msg.contains('signature') ||
      msg.contains('cipher')) {
    return 'YouTube rotó sus firmas y la librería necesita actualizarse (actualiza la app).';
  }
  if (msg.contains('videounplayableexception')) {
    return 'YouTube marcó este vídeo como no reproducible en este momento (puede ser temporal). Intenta otro o espera un poco.';
  }
  if (msg.contains('videounavailableexception')) {
    return 'YouTube no devolvió streams utilizables para este vídeo. Intenta con otro resultado.';
  }
  if (msg.contains('requestlimitexceeded') ||
      msg.contains('rate limit') ||
      msg.contains('too many requests')) {
    return 'YouTube ha limitado temporalmente las peticiones desde tu IP. Espera un par de minutos y vuelve a intentarlo.';
  }
  if (msg.contains('the page needs to be reloaded') ||
      msg.contains('reload')) {
    return 'YouTube pide token de sesión para este vídeo. La librería probó varios clientes pero todos fueron rechazados. Prueba otra canción; si se repite en todas, YouTube ha endurecido el anti-bot desde tu IP.';
  }
  if (msg.contains('timeout')) {
    return 'Se agotó el tiempo de espera. Reintenta con mejor conexión.';
  }
  if (error is FileSystemException) {
    return 'No se pudo guardar o leer el archivo local: ${error.message}';
  }
  return error.toString();
}
