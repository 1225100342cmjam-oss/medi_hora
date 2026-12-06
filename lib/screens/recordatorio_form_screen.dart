import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../theme.dart';

String _fmtFecha(DateTime f) =>
    '${f.day.toString().padLeft(2, '0')}/${f.month.toString().padLeft(2, '0')}/${f.year}';

/// Alta y edición de un recordatorio: hora, días de la semana y fechas de
/// inicio y fin. Valida horas, días, fechas y duplicados antes de guardar.
class RecordatorioFormScreen extends StatefulWidget {
  final Medicamento? med;
  final Recordatorio? recordatorio;

  const RecordatorioFormScreen({super.key, this.med, this.recordatorio});

  @override
  State<RecordatorioFormScreen> createState() => _RecordatorioFormScreenState();
}

class _RecordatorioFormScreenState extends State<RecordatorioFormScreen> {
  Medicamento? _med;
  late String _hora;
  late Set<DiaSemana> _dias;
  late DateTime _inicio;
  DateTime? _fin;
  String? _error;

  bool get _edicion => widget.recordatorio != null;

  @override
  void initState() {
    super.initState();
    final r = widget.recordatorio;
    _med = widget.med;
    _hora = r?.hora ?? '08:00';
    _dias = {...(r?.dias ?? DiaSemana.values)};
    _inicio = r?.fechaInicio ?? soloFecha(DateTime.now());
    _fin = r?.fechaFin;
  }

  TimeOfDay get _horaDelDia {
    final p = _hora.split(':');
    return TimeOfDay(
        hour: int.tryParse(p.first) ?? 8, minute: int.tryParse(p.last) ?? 0);
  }

  Future<void> _elegirHora() async {
    final t = await showTimePicker(
      context: context,
      initialTime: _horaDelDia,
      helpText: 'Hora del recordatorio',
      cancelText: 'Cancelar',
      confirmText: 'Aceptar',
    );
    if (t == null) return;
    setState(() => _hora =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}');
  }

  Future<void> _elegirInicio() async {
    final hoy = DateTime.now();
    final f = await showDatePicker(
      context: context,
      initialDate: _inicio,
      firstDate: DateTime(hoy.year - 1),
      lastDate: DateTime(hoy.year + 5),
      helpText: 'Fecha de inicio',
    );
    if (f != null) setState(() => _inicio = soloFecha(f));
  }

  Future<void> _elegirFin() async {
    final hoy = DateTime.now();
    final f = await showDatePicker(
      context: context,
      initialDate: _fin ?? (_inicio.isAfter(hoy) ? _inicio : hoy),
      firstDate: DateTime(hoy.year - 1),
      lastDate: DateTime(hoy.year + 5),
      helpText: 'Fecha de fin',
    );
    if (f != null) setState(() => _fin = soloFecha(f));
  }

  void _preset(Set<DiaSemana> dias) => setState(() => _dias = {...dias});

  void _guardar() {
    final app = context.read<AppState>();
    final med = _med;
    if (med == null) {
      setState(() => _error = 'Selecciona un medicamento.');
      return;
    }

    final String? err = _edicion
        ? app.updateRecordatorio(widget.recordatorio!,
            hora: _hora, dias: _dias, inicio: _inicio, fin: _fin)
        : app.addRecordatorio(med,
            hora: _hora, dias: _dias, inicio: _inicio, fin: _fin);

    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('Recordatorio guardado.'),
          behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final editables = app.visibleMeds.where(app.puedeEditarMed).toList();
    final aviso = _med == null ? null : app.avisoZonaHoraria(_med!.pacienteEmail);

    return Scaffold(
      backgroundColor: kFondo,
      appBar: AppBar(
        title: Text(_edicion ? 'Editar recordatorio' : 'Nuevo recordatorio'),
        backgroundColor: kPrimario,
        foregroundColor: kBlanco,
        elevation: 0,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 30),
          children: [
            if (widget.med == null && !_edicion)
              DropdownButtonFormField<Medicamento>(
                initialValue: editables.contains(_med) ? _med : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Medicamento'),
                items: [
                  for (final m in editables)
                    DropdownMenuItem(
                        value: m, child: Text('${m.nombre} · ${m.dosis}')),
                ],
                onChanged: (v) => setState(() => _med = v),
              )
            else
              Text(
                _med == null ? '' : '${_med!.nombre} · ${_med!.dosis}',
                style: const TextStyle(
                    color: kOscuro, fontSize: 18, fontWeight: FontWeight.bold),
              ),
            const SizedBox(height: 18),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.access_time_rounded, color: kPrimario),
              title: const Text('Hora'),
              subtitle: Text(
                _horaDelDia.format(context),
                style: const TextStyle(
                    color: kPrimarioOscuro,
                    fontSize: 24,
                    fontWeight: FontWeight.bold),
              ),
              trailing: const Icon(Icons.edit_outlined),
              onTap: _elegirHora,
            ),
            const SizedBox(height: 8),
            const Text('Días de la semana',
                style: TextStyle(
                    color: kOscuro, fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final d in DiaSemana.values)
                  FilterChip(
                    label: Text(d.corto),
                    selected: _dias.contains(d),
                    onSelected: (v) => setState(() {
                      if (v) {
                        _dias.add(d);
                      } else {
                        _dias.remove(d);
                      }
                    }),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => _preset({...DiaSemana.values}),
                  child: const Text('Todos'),
                ),
                TextButton(
                  onPressed: () => _preset({
                    DiaSemana.lunes,
                    DiaSemana.martes,
                    DiaSemana.miercoles,
                    DiaSemana.jueves,
                    DiaSemana.viernes,
                  }),
                  child: const Text('Lunes a viernes'),
                ),
                TextButton(
                  onPressed: () =>
                      _preset({DiaSemana.sabado, DiaSemana.domingo}),
                  child: const Text('Fines de semana'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_available_outlined, color: kPrimario),
              title: const Text('Fecha de inicio'),
              subtitle: Text(_fmtFecha(_inicio)),
              onTap: _elegirInicio,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_busy_outlined, color: kPrimario),
              title: const Text('Fecha de fin (opcional)'),
              subtitle: Text(_fin == null ? 'Sin fecha de fin' : _fmtFecha(_fin!)),
              trailing: _fin == null
                  ? null
                  : IconButton(
                      tooltip: 'Quitar fecha de fin',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() => _fin = null),
                    ),
              onTap: _elegirFin,
            ),
            if (aviso != null)
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF4E5),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: kNaranja),
                ),
                child: Text(aviso,
                    style: const TextStyle(color: kNaranja, fontSize: 13)),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: const TextStyle(color: kRojo)),
              ),
            const SizedBox(height: 22),
            SizedBox(
              height: 54,
              child: FilledButton(
                onPressed: _guardar,
                child: const Text('Guardar recordatorio'),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'Define los horarios según la indicación de tu profesional de '
              'la salud. MediHora no sugiere dosis ni cómo compensar una toma '
              'omitida.',
              style: TextStyle(color: kTextoSecundario, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
