import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../theme.dart';
import 'recordatorio_form_screen.dart';

String _fmtFecha(DateTime f) =>
    '${f.day.toString().padLeft(2, '0')}/${f.month.toString().padLeft(2, '0')}/${f.year}';

/// Lista de recordatorios. Si se indica [med] muestra solo los de ese
/// medicamento; si no, los de todos los medicamentos que el usuario puede ver.
class RecordatoriosScreen extends StatelessWidget {
  final Medicamento? med;

  const RecordatoriosScreen({super.key, this.med});

  String _hora(BuildContext context, String hora) {
    final p = hora.split(':');
    final h = int.tryParse(p.first);
    final m = p.length > 1 ? int.tryParse(p[1]) : null;
    if (h == null || m == null) return hora;
    return TimeOfDay(hour: h, minute: m).format(context);
  }

  void _aviso(BuildContext context, String texto) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(texto), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _eliminar(BuildContext context, Recordatorio r) async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Eliminar recordatorio'),
        content: const Text(
          'Si ya tiene tomas registradas solo se pausará para conservar el '
          'historial.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kRojo),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmar != true || !context.mounted) return;
    try {
      final pausado = context.read<AppState>().eliminarRecordatorio(r);
      _aviso(context,
          pausado ? 'Recordatorio pausado: conserva su historial.' : 'Recordatorio eliminado.');
    } catch (_) {
      _aviso(context, 'No tienes permiso para eliminar este recordatorio.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final medicamentos = med != null
        ? [med!].where((m) => m.activo).toList()
        : app.visibleMeds;
    final editables =
        medicamentos.where((m) => app.puedeEditarMed(m)).toList();
    final pacienteEmail = medicamentos.isEmpty
        ? app.current?.email
        : medicamentos.first.pacienteEmail;
    final aviso =
        pacienteEmail == null ? null : app.avisoZonaHoraria(pacienteEmail);

    return Scaffold(
      backgroundColor: kFondo,
      appBar: AppBar(
        title: Text(med == null ? 'Recordatorios' : 'Recordatorios de ${med!.nombre}'),
        backgroundColor: kPrimario,
        foregroundColor: kBlanco,
        elevation: 0,
      ),
      floatingActionButton: editables.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => RecordatorioFormScreen(
                    med: med ?? (editables.length == 1 ? editables.first : null),
                  ),
                ),
              ),
              backgroundColor: kPrimario,
              foregroundColor: kBlanco,
              icon: const Icon(Icons.add_alarm_rounded),
              label: const Text('Agregar horario'),
            ),
      body: SafeArea(
        child: medicamentos.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Todavía no hay medicamentos con recordatorios.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kTextoSecundario),
                  ),
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
                children: [
                  if (aviso != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF4E5),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: kNaranja),
                      ),
                      child: Text(aviso,
                          style: const TextStyle(color: kNaranja, fontSize: 13)),
                    ),
                  for (final m in medicamentos) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                      child: Text(
                        '${m.nombre} · ${m.dosis}',
                        style: const TextStyle(
                          color: kOscuro,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (app.recordatoriosDe(m).isEmpty)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(4, 0, 4, 12),
                        child: Text(
                          'Sin recordatorios. Agrega un horario para recibir avisos.',
                          style: TextStyle(color: kTextoSecundario),
                        ),
                      ),
                    for (final r in app.recordatoriosDe(m))
                      _tarjeta(context, app, m, r),
                  ],
                  const SizedBox(height: 12),
                  const Text(
                    'MediHora organiza tus horarios; no sustituye las '
                    'indicaciones de un profesional de la salud.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kTextoSecundario, fontSize: 12),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _tarjeta(
      BuildContext context, AppState app, Medicamento m, Recordatorio r) {
    final puede = app.puedeEditarMed(m);
    final rango = r.fechaFin == null
        ? 'Desde ${_fmtFecha(r.fechaInicio)}'
        : '${_fmtFecha(r.fechaInicio)} al ${_fmtFecha(r.fechaFin!)}';

    return Opacity(
      opacity: r.activo ? 1 : 0.6,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        decoration: BoxDecoration(
          color: kBlanco,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: kPrimarioClaro),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _hora(context, r.hora),
                    style: const TextStyle(
                      color: kPrimarioOscuro,
                      fontSize: 26,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(r.diasLabel,
                      style: const TextStyle(
                          color: kOscuro, fontWeight: FontWeight.w600)),
                  Text(rango,
                      style: const TextStyle(
                          color: kTextoSecundario, fontSize: 12)),
                  if (!r.activo)
                    const Text('En pausa',
                        style: TextStyle(
                            color: kNaranja,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            Switch(
              value: r.activo,
              onChanged: puede
                  ? (v) {
                      final err = app.cambiarActivoRecordatorio(r, v);
                      if (err != null) _aviso(context, err);
                    }
                  : null,
            ),
            if (puede)
              PopupMenuButton<String>(
                onSelected: (op) {
                  if (op == 'editar') {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            RecordatorioFormScreen(med: m, recordatorio: r),
                      ),
                    );
                  } else {
                    _eliminar(context, r);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'editar', child: Text('Editar')),
                  PopupMenuItem(value: 'eliminar', child: Text('Eliminar')),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
