import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:local_auth/local_auth.dart';

import 'biometria.dart';

/// Biometría del dispositivo (huella, rostro) con `local_auth`.
class BiometriaService implements ProveedorBiometria {
  final LocalAuthentication _auth = LocalAuthentication();

  @override
  Future<bool> disponible() async {
    if (kIsWeb) return false;
    try {
      final hay = await _auth.getAvailableBiometrics();
      return hay.isNotEmpty && await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> autenticar(String motivo) async {
    if (kIsWeb) return false;
    try {
      return await _auth.authenticate(
        localizedReason: motivo,
        options: const AuthenticationOptions(
          // Solo biometría: el PIN de la app ya es la alternativa.
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
    } catch (_) {
      return false;
    }
  }
}
