/// Contrato para el desbloqueo biométrico. La implementación real usa
/// `local_auth` (ver `biometria_service.dart`); las pruebas usan una falsa.
abstract class ProveedorBiometria {
  /// `true` si el dispositivo tiene biometría o credencial de pantalla
  /// configurada.
  Future<bool> disponible();

  /// Muestra el diálogo del sistema. Devuelve `true` si la persona se
  /// autenticó.
  Future<bool> autenticar(String motivo);
}
