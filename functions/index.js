const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');

initializeApp();

exports.enviarPush = onDocumentCreated('notificaciones/{id}', async (event) => {
  const n = event.data && event.data.data();
  if (!n) return;

  const dest = String(n.destinatarioEmail || '').toLowerCase();
  const autor = String(n.creadaPor || '').toLowerCase();
  // El autor ya vio el aviso en su propio teléfono.
  if (!dest || dest === autor) return;

  const ref = getFirestore().doc(`users/${dest}`);
  const snap = await ref.get();
  const tokens = snap.get('tokens') || [];
  if (!tokens.length) return;

  // Respeta "ocultar medicamento en pantalla de bloqueo".
  const discreto = snap.get('ocultarEnBloqueo') === true;

  const res = await getMessaging().sendEachForMulticast({
    tokens,
    notification: discreto
      ? { title: 'MediHora', body: 'Tienes un aviso nuevo.' }
      : { title: n.titulo || 'MediHora', body: n.cuerpo || '' },
    data: {
      tipo: String(n.tipo || ''),
      refTipo: String(n.referenciaTipo || ''),
      refId: String(n.referenciaId || ''),
    },
    android: { priority: 'high' },
  });

  // Limpia tokens que ya no existen.
  const invalidos = [];
  res.responses.forEach((r, i) => {
    const c = r.error && r.error.code;
    if (c === 'messaging/registration-token-not-registered' ||
        c === 'messaging/invalid-registration-token') invalidos.push(tokens[i]);
  });
  if (invalidos.length) {
    await ref.update({ tokens: FieldValue.arrayRemove(...invalidos) });
  }
});