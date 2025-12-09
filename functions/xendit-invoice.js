/**
 * Firebase Cloud Function untuk generate Xendit Invoice
 * Digunakan oleh Flutter app untuk hybrid QR payment system
 * 
 * Deploy: firebase deploy --only functions:createXenditInvoice
 */

const functions = require('firebase-functions');
const admin = require('firebase-admin');
const axios = require('axios');

// Initialize Firebase Admin if not already done in index.js
// admin.initializeApp();

/**
 * HTTP Cloud Function untuk membuat Xendit Invoice
 * Endpoint: POST /createXenditInvoice
 * 
 * Request body:
 * {
 *   "external_id": "SNAP-booking-id-timestamp",
 *   "amount": 250000,
 *   "currency": "IDR",
 *   "description": "Booking Photobooth - Customer Name (duration jam)",
 *   "customer": {
 *     "given_names": "Customer Name",
 *     "email": "customer@snapspace.local",
 *     "mobile_number": "+62"
 *   },
 *   "items": [{...}],
 *   "metadata": {
 *     "booking_id": "booking-123",
 *     "customer_name": "John Doe",
 *     "duration_hours": "1",
 *     "qr_type": "HYBRID"
 *   }
 * }
 */
exports.createXenditInvoice = functions.https.onRequest(async (req, res) => {
    // CORS setup
    res.set('Access-Control-Allow-Origin', '*');
    res.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.set('Access-Control-Allow-Headers', 'Content-Type, Authorization');

    if (req.method === 'OPTIONS') {
        res.status(200).send('');
        return;
    }

    if (req.method !== 'POST') {
        res.status(405).json({ error: 'Method not allowed' });
        return;
    }

    try {
        // Verify Firebase Auth token from Flutter app
        const authHeader = req.headers.authorization;
        if (!authHeader || !authHeader.startsWith('Bearer ')) {
            res.status(401).json({ error: 'Unauthorized: Missing auth token' });
            return;
        }

        const token = authHeader.substring(7);
        const decodedToken = await admin.auth().verifyIdToken(token);
        const userId = decodedToken.uid;

        // Get Xendit API key from Firestore config
        const configDoc = await admin
            .firestore()
            .collection('system_config')
            .doc('payment_xendit')
            .get();

        if (!configDoc.exists) {
            res.status(500).json({ error: 'Xendit config not found' });
            return;
        }

        const xenditApiKey = configDoc.data().api_key;
        const xenditMode = configDoc.data().mode || 'SANDBOX';

        if (!xenditApiKey) {
            res.status(500).json({ error: 'Xendit API key not configured' });
            return;
        }

        // Prepare Xendit payload
        const payload = req.body;
        const externalId = payload.external_id;

        // Validate required fields
        if (!externalId || !payload.amount || !payload.description) {
            res.status(400).json({ error: 'Missing required fields' });
            return;
        }

        // Call Xendit API to create invoice
        const xenditUrl =
            xenditMode === 'SANDBOX'
                ? 'https://api.xendit.co'
                : 'https://api.xendit.co';

        const response = await axios.post(`${xenditUrl}/v2/invoices`, payload, {
            auth: {
                username: xenditApiKey,
                password: '',
            },
            headers: {
                'Content-Type': 'application/json',
            },
        });

        const invoiceData = response.data;

        // Log invoice creation untuk audit trail
        await admin
            .firestore()
            .collection('payments')
            .doc(externalId)
            .set(
                {
                    xendit_invoice_id: invoiceData.id,
                    xendit_external_id: externalId,
                    xendit_invoice_url: invoiceData.invoice_url,
                    xendit_mode: xenditMode,
                    xendit_status: invoiceData.status,
                    xendit_created_at: admin.firestore.FieldValue.serverTimestamp(),
                    xendit_expires_at: invoiceData.expiry_date,
                    created_by: userId,
                    booking_id: payload.metadata?.booking_id,
                },
                { merge: true }
            );

        // Return success response
        res.status(200).json({
            success: true,
            id: invoiceData.id,
            invoice_url: invoiceData.invoice_url,
            external_id: externalId,
            amount: invoiceData.amount,
            status: invoiceData.status,
            expiry_date: invoiceData.expiry_date,
        });
    } catch (error) {
        console.error('Error creating Xendit invoice:', error);

        // Handle Xendit API errors
        if (error.response) {
            res.status(error.response.status).json({
                error: 'Xendit API error',
                details: error.response.data,
            });
        } else {
            res.status(500).json({
                error: 'Failed to create invoice',
                message: error.message,
            });
        }
    }
});

/**
 * HTTP Cloud Function untuk handle Xendit Invoice webhook
 * Xendit akan POST ke endpoint ini ketika status invoice berubah
 * 
 * Setup di Xendit Dashboard:
 * - URL: https://region-projectId.cloudfunctions.net/handleXenditWebhook
 * - Event: Invoice paid
 */
exports.handleXenditWebhook = functions.https.onRequest(async (req, res) => {
    if (req.method !== 'POST') {
        res.status(405).json({ error: 'Method not allowed' });
        return;
    }

    try {
        const webhookData = req.body;
        const webhookToken = req.headers['x-xendit-webhook-token'];

        // Verify webhook token (get dari Xendit dashboard)
        const expectedToken = process.env.XENDIT_WEBHOOK_TOKEN;
        if (webhookToken !== expectedToken) {
            console.warn('Invalid webhook token:', webhookToken);
            res.status(401).json({ error: 'Unauthorized' });
            return;
        }

        const invoiceId = webhookData.id;
        const externalId = webhookData.external_id;
        const status = webhookData.status;
        const paidAmount = webhookData.paid_amount;

        console.log(
            `Xendit webhook: Invoice ${invoiceId} status changed to ${status}`
        );

        // Update payment record in Firestore
        if (externalId) {
            const paymentRef = admin
                .firestore()
                .collection('payments')
                .doc(externalId);

            await paymentRef.set(
                {
                    xendit_status: status,
                    xendit_paid_amount: paidAmount,
                    xendit_webhook_received_at: admin.firestore.FieldValue.serverTimestamp(),
                },
                { merge: true }
            );

            // Jika invoice sudah dibayar (PAID), update booking status
            if (status === 'PAID' || status === 'SETTLED') {
                const paymentDoc = await paymentRef.get();
                const bookingId = paymentDoc.data()?.booking_id;

                if (bookingId) {
                    // Update booking ke approved
                    await admin
                        .firestore()
                        .collection('bookings')
                        .doc(bookingId)
                        .set(
                            {
                                status: 'approved',
                                payment_status: 'PAID',
                                payment_reference_id: externalId,
                                payment_completed_at:
                                    admin.firestore.FieldValue.serverTimestamp(),
                            },
                            { merge: true }
                        );

                    console.log(`Booking ${bookingId} approved after Xendit payment`);
                }
            }

            // Jika invoice expired atau failed
            if (status === 'EXPIRED' || status === 'FAILED') {
                const paymentDoc = await paymentRef.get();
                const bookingId = paymentDoc.data()?.booking_id;

                if (bookingId) {
                    await admin
                        .firestore()
                        .collection('bookings')
                        .doc(bookingId)
                        .set(
                            {
                                status: 'rejected',
                                payment_status: status,
                                rejectionReason:
                                    status === 'EXPIRED'
                                        ? 'Payment expired'
                                        : 'Payment failed',
                            },
                            { merge: true }
                        );

                    console.log(`Booking ${bookingId} rejected after Xendit ${status}`);
                }
            }
        }

        // Acknowledge webhook received
        res.status(200).json({ acknowledged: true });
    } catch (error) {
        console.error('Error handling Xendit webhook:', error);
        res.status(500).json({
            error: 'Failed to process webhook',
            message: error.message,
        });
    }
});

/**
 * Scheduled Cloud Function untuk auto-expire invoices yang belum dibayar
 * Run setiap 1 menit untuk check unpaid invoices
 */
exports.expireUnpaidInvoices = functions.pubsub
    .schedule('every 1 minutes')
    .onRun(async (context) => {
        try {
            const now = new Date();
            const fiveMinutesAgo = new Date(now.getTime() - 5 * 60000);

            // Find pending payments yang sudah passed expiry time
            const expiredPayments = await admin
                .firestore()
                .collection('payments')
                .where('status', '==', 'PENDING')
                .where('xendit_status', '==', 'PENDING')
                .where('expires_at', '<', fiveMinutesAgo)
                .get();

            console.log(`Found ${expiredPayments.docs.length} expired invoices`);

            // Update each expired payment
            for (const doc of expiredPayments.docs) {
                const paymentData = doc.data();
                const bookingId = paymentData.booking_id;

                // Mark payment as expired
                await doc.ref.set(
                    {
                        status: 'EXPIRED',
                        xendit_status: 'EXPIRED',
                        updated_at: admin.firestore.FieldValue.serverTimestamp(),
                    },
                    { merge: true }
                );

                // Mark booking as rejected
                if (bookingId) {
                    await admin
                        .firestore()
                        .collection('bookings')
                        .doc(bookingId)
                        .set(
                            {
                                status: 'rejected',
                                payment_status: 'EXPIRED',
                                rejectionReason: 'Payment expired',
                            },
                            { merge: true }
                        );

                    console.log(`Auto-expired booking: ${bookingId}`);
                }
            }

            return null;
        } catch (error) {
            console.error('Error expiring unpaid invoices:', error);
            return null;
        }
    });
