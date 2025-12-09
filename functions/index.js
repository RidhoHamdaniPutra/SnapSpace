const functions = require('firebase-functions');
const admin = require('firebase-admin');
const cors = require('cors')({ origin: true });
const fetch = (...args) => import('node-fetch').then(({ default: f }) => f(...args));

try {
  admin.initializeApp();
} catch (e) {
  // already initialized in emulator or subsequent invocations
}

const db = admin.firestore();
const XSECRET = functions.config().xendit?.secret;
const CTOKEN = functions.config().xendit?.callback;

// Ambil nominal dari booking berdasarkan booking ID.
// Field: price (harga per jam) × duration (jumlah jam).
async function getOrderAmount(bookingId) {
  const snap = await db.collection('bookings').doc(bookingId).get();
  const data = snap.data() || {};
  // price (per jam) dan duration (jam) di-hitung saat booking dibuat
  const price = data.price || 0;
  const durationHours = data.durationHours || 1;
  const amount = price * durationHours;
  return amount;
}

// HTTP endpoint to set photobooth_admin claim for a user (by email or uid).
// Security: caller must be signed-in and have custom claim `system_admin: true`.
exports.setPhotoboothAdmin = functions.https.onRequest((req, res) => {
  cors(req, res, async () => {
    if (req.method !== 'POST') return res.status(405).json({ error: 'Only POST' });

    const authHeader = req.get('Authorization') || '';
    const match = authHeader.match(/^Bearer\s+(.*)$/i);
    const idToken = match ? match[1] : (req.body && req.body.idToken) || null;
    if (!idToken) return res.status(401).json({ error: 'Missing ID token' });

    let caller;
    try {
      caller = await admin.auth().verifyIdToken(idToken);
    } catch (e) {
      return res.status(401).json({ error: 'Invalid ID token', detail: String(e) });
    }

    if (!caller || !caller.system_admin) {
      return res.status(403).json({ error: 'Forbidden: requires system_admin claim' });
    }

    const { email, uid } = req.body || {};
    if (!email && !uid) return res.status(400).json({ error: 'Provide email or uid' });

    try {
      let targetUser;
      if (email) {
        targetUser = await admin.auth().getUserByEmail(email);
      } else {
        targetUser = await admin.auth().getUser(uid);
      }

      const existing = targetUser.customClaims || {};
      existing.photobooth_admin = true;
      await admin.auth().setCustomUserClaims(targetUser.uid, existing);

      // Update Firestore docs: prefer the new `photobooth_admins` collection
      // but also keep the legacy `users` doc in sync for compatibility.
      const adminRef = db.collection('photobooth_admins').doc(targetUser.uid);
      await adminRef.set({
        role: 'photobooth_admin',
        verified: true,
        verifiedAt: admin.firestore.FieldValue.serverTimestamp(),
      }, { merge: true });

      // Update legacy users collection as well (merge) so older codepaths keep working.
      const userRef = db.collection('users').doc(targetUser.uid);
      await userRef.set({
        role: 'photobooth_admin',
        verified: true,
        verifiedAt: admin.firestore.FieldValue.serverTimestamp(),
      }, { merge: true });

      return res.json({ success: true, uid: targetUser.uid });
    } catch (e) {
      console.error('setPhotoboothAdmin error', e);
      return res.status(500).json({ error: String(e) });
    }
  });
});

// HTTP endpoint to delete a booking document using the Admin SDK.
// Security: caller must be signed-in and have custom claim `system_admin` or `photobooth_admin`.
exports.deleteBooking = functions.https.onRequest((req, res) => {
  cors(req, res, async () => {
    if (req.method !== 'POST') return res.status(405).json({ error: 'Only POST' });

    const authHeader = req.get('Authorization') || '';
    const match = authHeader.match(/^Bearer\s+(.*)$/i);
    const idToken = match ? match[1] : (req.body && req.body.idToken) || null;
    if (!idToken) return res.status(401).json({ error: 'Missing ID token' });

    let caller;
    try {
      caller = await admin.auth().verifyIdToken(idToken);
    } catch (e) {
      return res.status(401).json({ error: 'Invalid ID token', detail: String(e) });
    }

    if (!caller || !(caller.system_admin || caller.photobooth_admin)) {
      return res.status(403).json({ error: 'Forbidden: requires admin claim' });
    }

    const { bookingId } = req.body || {};
    if (!bookingId) return res.status(400).json({ error: 'bookingId required' });

    try {
      await db.collection('bookings').doc(bookingId).delete();
      return res.json({ success: true, bookingId });
    } catch (e) {
      console.error('deleteBooking error', e);
      return res.status(500).json({ error: String(e) });
    }
  });
});

// Membuat QRIS dinamis via Xendit. Client memanggil callable ini.
exports.createQrPayment = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError('unauthenticated', 'Harus login');
  }

  const { bookingId } = data || {};
  if (!bookingId) {
    throw new functions.https.HttpsError('invalid-argument', 'bookingId wajib diisi');
  }
  if (!XSECRET) {
    throw new functions.https.HttpsError('failed-precondition', 'Secret Xendit belum dikonfigurasi');
  }

  const amount = await getOrderAmount(bookingId);
  if (!amount || amount <= 0) {
    throw new functions.https.HttpsError('failed-precondition', 'Nominal booking tidak valid');
  }

  const referenceId = `booking-${bookingId}-${Date.now()}`;
  const body = {
    reference_id: referenceId,
    type: 'DYNAMIC',
    currency: 'IDR',
    amount,
    expires_at: new Date(Date.now() + 15 * 60 * 1000).toISOString(),
    metadata: { bookingId, userId: context.auth.uid },
  };

  const res = await fetch('https://api.xendit.co/qr_codes', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: 'Basic ' + Buffer.from(`${XSECRET}:`).toString('base64'),
    },
    body: JSON.stringify(body),
  });

  if (!res.ok) {
    const text = await res.text();
    throw new functions.https.HttpsError('internal', `Xendit error: ${text}`);
  }

  const qr = await res.json();

  await db.collection('payments').doc(referenceId).set({
    status: qr.status ?? 'PENDING',
    qr_id: qr.id,
    qr_string: qr.qr_string,
    amount,
    bookingId,
    userId: context.auth.uid,
    channel: 'QRIS',
    created_at: admin.firestore.FieldValue.serverTimestamp(),
    expires_at: qr.expires_at
      ? admin.firestore.Timestamp.fromDate(new Date(qr.expires_at))
      : null,
  });

  return { referenceId, qrString: qr.qr_string, expiresAt: qr.expires_at };
});

// Webhook dari Xendit untuk update status pembayaran.
exports.xenditWebhook = functions.https.onRequest(async (req, res) => {
  if (req.method !== 'POST') return res.status(405).send('Method not allowed');
  if (!CTOKEN || req.headers['x-callback-token'] !== CTOKEN) {
    return res.status(401).send('Invalid token');
  }

  const event = req.body;
  const ref = event?.data?.reference_id;
  const status = event?.data?.status;
  if (!ref || !status) return res.status(400).send('Bad payload');

  const update = {
    status,
    updated_at: admin.firestore.FieldValue.serverTimestamp(),
  };
  if (status === 'SUCCEEDED') {
    update.paid_at = admin.firestore.FieldValue.serverTimestamp();
  }

  await db.collection('payments').doc(ref).set(update, { merge: true });

  // Sinkronkan booking status jika pembayaran berhasil
  const bookingId = event?.data?.metadata?.bookingId;
  if (bookingId && status === 'SUCCEEDED') {
    await db.collection('bookings').doc(bookingId).set(
      {
        status: 'approved', // Update status booking ke approved
        payment_status: 'PAID',
        payment_reference_id: ref,
        payment_completed_at: admin.firestore.FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    console.log(`Booking ${bookingId} automatically approved after payment success`);
  }

  return res.status(200).send('OK');
});
