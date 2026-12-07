const { initializeApp, cert } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');

initializeApp({
  credential: cert(require('./serviceAccountKey.json')),
});
const db = getFirestore();

// Solo se envían avisos creados en los últimos 10 minutos.
const VENTANA_MS = 10 * 60 * 1000;

async function enviar(doc) {
  const n = doc.data();
  if (n.pushEnviado) return;

  // Se marca primero para no enviar dos veces el mismo aviso.
  await doc.ref.update({ pushEnviado: true });

  const dest = String(n.destinatarioEmail || '').toLowerCase();
  const autor = String(n.creadaPor || '').toLowerCase();
  // El autor ya vio el aviso en su propio teléfono.
  if (!dest || dest === autor) return;

  const userRef = db.doc(`users/${dest}`);
  const user = await userRef.get();
  const tokens = user.get('tokens') || [];
  if (!tokens.length) {
    console.log(`Sin tokens para ${dest}: nada que enviar.`);
    return;
  }

  // Respeta "ocultar medicamento en pantalla de bloqueo".
  const discreto = user.get('ocultarEnBloqueo') === true;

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
    await userRef.update({ tokens: FieldValue.arrayRemove(...invalidos) });
  }
  console.log(`Aviso enviado a ${dest}: ${res.successCount} ok, ${res.failureCount} fallos`);
}

db.collection('notificaciones').onSnapshot(
  (snap) => {
    for (const c of snap.docChanges()) {
      if (c.type !== 'added') continue;
      if (Date.now() - c.doc.createTime.toMillis() > VENTANA_MS) continue;
      enviar(c.doc).catch((e) => console.error('Error al enviar:', e));
    }
  },
  (err) => console.error('Error al escuchar:', err),
);

console.log('Enviando notificaciones push... (Ctrl+C para detener)');