import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../alarm_scheduler.dart';
import '../app_state.dart';
import '../models.dart';
import '../theme.dart';

/// Formulario único de Configuración General. La configuración es PERSONAL:
/// se guarda por usuario y no se comparte con los cuidadores vinculados.
class AjustesGeneralesScreen extends StatefulWidget {
  const AjustesGeneralesScreen({super.key});

  @override
  State<AjustesGeneralesScreen> createState() => _AjustesGeneralesScreenState();
}

class _AjustesGeneralesScreenState extends State<AjustesGeneralesScreen> {
  late ConfiguracionGeneral _c;
  late final TextEditingController _minutos;
  late final TextEditingController _umbral;
  final _form = GlobalKey<FormState>();
  EstadoAlarmas? _estadoAlarmas;

  Future<void> _cargarEstadoAlarmas() async {
    final s = context.read<AppState>().alarmas;
    final e = s == null ? EstadoAlarmas.noSoportado : await s.estado();
    if (mounted) setState(() => _estadoAlarmas = e);
  }

  Future<void> _activarAlarmas() async {
    final s = context.read<AppState>().alarmas;
    if (s == null) return;
    final e = await s.solicitarPermisos();
    if (!mounted) return;
    setState(() => _estadoAlarmas = e);
    await context.read<AppState>().reprogramarAlarmas();
  }

  Future<void> _probarAlarma() async {
    final s = context.read<AppState>().alarmas;
    if (s == null) return;
    await s.probar(segundos: 10);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Sonará una alarma de prueba en 10 segundos. Puedes bloquear la '
          'pantalla para comprobarlo.',
        ),
      ),
    );
  }

  Widget _seccionAlarmas() {
    final e = _estadoAlarmas;
    final String texto;
    if (e == null) {
      texto = 'Comprobando permisos...';
    } else if (!e.soportado) {
      texto = 'Las alarmas del sistema no están disponibles en este '
          'dispositivo.';
    } else if (!e.notificacionesPermitidas) {
      texto = 'Las notificaciones están desactivadas: no sonará ningún '
          'recordatorio.';
    } else if (!e.alarmasExactas) {
      texto = 'Falta el permiso de alarmas exactas: los avisos pueden '
          'retrasarse varios minutos.';
    } else {
      texto = 'Todo listo: tus recordatorios sonarán a su hora.';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: kBlanco,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kPrimarioClaro),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                e?.todoListo == true
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_off_outlined,
                color: e?.todoListo == true ? kPrimario : kNaranja,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Alarmas del sistema',
                  style: TextStyle(
                    color: kOscuro,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(texto, style: const TextStyle(height: 1.4)),
          if (e != null && e.soportado) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: [
                if (!e.todoListo)
                  FilledButton(
                    onPressed: _activarAlarmas,
                    child: const Text('Activar permisos'),
                  ),
                OutlinedButton(
                  onPressed: e.notificacionesPermitidas ? _probarAlarma : null,
                  child: const Text('Probar alarma'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _cargarEstadoAlarmas();
    final actual = context.read<AppState>().config;
    _c = ConfiguracionGeneral.fromJson(actual.toJson());
    _minutos = TextEditingController(text: '${_c.minutosPosposicion}');
    _umbral = TextEditingController(text: '${_c.umbralExistenciasBajas}');
  }

  @override
  void dispose() {
    _minutos.dispose();
    _umbral.dispose();
    super.dispose();
  }

  String? _entero(String? v, int min, int max) {
    final n = int.tryParse((v ?? '').trim());
    if (n == null || n < min || n > max) {
      return 'Ingresa un número entre $min y $max';
    }
    return null;
  }

  void _guardar() {
    if (!_form.currentState!.validate()) return;
    if (_c.canales.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Selecciona al menos un canal.')),
      );
      return;
    }
    _c.minutosPosposicion = int.parse(_minutos.text.trim());
    _c.umbralExistenciasBajas = int.parse(_umbral.text.trim());
    context.read<AppState>().guardarConfig(_c);
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Configuración guardada.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kFondo,
      appBar: AppBar(
        title: const Text('Configuración general'),
        backgroundColor: kPrimario,
        foregroundColor: kBlanco,
        elevation: 0,
      ),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 30),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: kPrimarioClaro,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Text(
                  'Esta configuración es personal: solo se aplica a tu cuenta '
                  'y no se comparte con tus cuidadores vinculados.',
                  style: TextStyle(color: kPrimarioOscuro, height: 1.4),
                ),
              ),
              const SizedBox(height: 14),
              _seccionAlarmas(),
              const SizedBox(height: 18),
              TextFormField(
                controller: _minutos,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Minutos de posposición',
                  helperText: 'Entre 1 y 120 minutos.',
                ),
                validator: (v) => _entero(v, 1, 120),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _umbral,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Umbral de existencias bajas (unidades)',
                  helperText:
                      'Se marca "bajo" cuando quedan estas unidades o menos.',
                ),
                validator: (v) => _entero(v, 0, 999),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: kZonasHorarias.contains(_c.zonaHoraria)
                    ? _c.zonaHoraria
                    : kZonasHorarias.first,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Zona horaria',
                  helperText:
                      'Los horarios se calculan hoy con la zona del dispositivo.',
                ),
                items: [
                  for (final z in kZonasHorarias)
                    DropdownMenuItem(value: z, child: Text(z)),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _c.zonaHoraria = v);
                },
              ),
              const SizedBox(height: 22),
              const Text(
                'Canales de notificación',
                style: TextStyle(
                    color: kOscuro, fontSize: 16, fontWeight: FontWeight.bold),
              ),
              for (final canal in CanalNotificacion.values)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(canal.label),
                  value: _c.canales.contains(canal),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      _c.canales.add(canal);
                    } else {
                      _c.canales.remove(canal);
                    }
                  }),
                ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Alertas de tomas omitidas'),
                value: _c.alertasTomasOmitidas,
                onChanged: (v) => setState(() => _c.alertasTomasOmitidas = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Alertas de existencias bajas'),
                value: _c.alertasExistenciasBajas,
                onChanged: (v) =>
                    setState(() => _c.alertasExistenciasBajas = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Ocultar el medicamento en la pantalla bloqueada'),
                subtitle: const Text(
                  'Las notificaciones usarán un mensaje discreto.',
                ),
                value: _c.ocultarMedicamentoEnBloqueo,
                onChanged: (v) =>
                    setState(() => _c.ocultarMedicamentoEnBloqueo = v),
              ),
              const SizedBox(height: 22),
              const Text(
                'Accesibilidad',
                style: TextStyle(
                    color: kOscuro, fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<double>(
                initialValue: const [1.0, 1.15, 1.3, 1.5].contains(_c.escalaTexto)
                    ? _c.escalaTexto
                    : 1.0,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Tamaño del texto',
                  helperText: 'Se aplica a toda la aplicación al guardar.',
                ),
                items: const [
                  DropdownMenuItem(value: 1.0, child: Text('Normal')),
                  DropdownMenuItem(value: 1.15, child: Text('Grande')),
                  DropdownMenuItem(value: 1.3, child: Text('Muy grande')),
                  DropdownMenuItem(value: 1.5, child: Text('Extra grande')),
                ],
                onChanged: (v) => setState(() => _c.escalaTexto = v ?? 1.0),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Alto contraste'),
                subtitle: const Text(
                    'Texto negro, bordes marcados y botones más oscuros.'),
                value: _c.altoContraste,
                onChanged: (v) => setState(() => _c.altoContraste = v),
              ),
              const SizedBox(height: 20),
              SizedBox(
                height: 54,
                child: FilledButton(
                  onPressed: _guardar,
                  child: const Text('Guardar'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
