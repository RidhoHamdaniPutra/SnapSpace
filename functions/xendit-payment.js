/**
 * Firebase Cloud Function: Xendit Invoice Creation
 * 
 * Purpose: Generate Xendit invoice dengan booking data
 * Security: Handles API key securely di backend (tidak exposed ke client)
 * 
 * Deploy: firebase deploy --only functions:createXenditInvoice
 */

const functions = require('firebase-functions');
const admin = require('firebase-admin');
const axios = require('axios');

/**
 * HTTP Cloud Function untuk create Xendit Invoice
 * 
 * Request:
 * POST /createXenditInvoice
 * Authorization: Bearer {firebase-auth-token}
 * 
 * Body:
 * {
 *   "external_id": "booking-xxx-timestamp",
 *   "amount": 350000,
 *   "payer_email": "customer@snapspace.local",
 *   "description": "Booking Photobooth - Customer Name (1 jam)",
 *   "invoice_duration": 300,
 *   "metadata": {
 *     "booking_id": "booking-xxx",
 *     "customer_name": "John Doe",
 *     "booth_name": "Booth A",
 *     "booking_date": "2025-12-07",
 *     "booking_time": "20:38",
 *     "duration_hours": "1",
 *     "booking_data": "=== SNAPSPACE BOOKING ===\nBooking ID: ...\n"
 *   }
 * }
 * 
 * Response:
 * {
 *   "id": "inv_xxxxxxxxxx",
 *   "invoice_url": "https://app.xendit.co/invoice/...",
 *   "external_id": "booking-xxx-timestamp",
 *   "amount": 350000
 * }
 */
exports.createXenditInvoice = functions.https.onRequest(async (req, res) => {
    // CORS headers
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
        // Verify Firebase Auth token
        const authHeader = req.headers.authorization;
        if (!authHeader || !authHeader.startsWith('Bearer ')) {
            res.status(401).json({ error: 'Unauthorized: Missing or invalid auth token' });
            return;
        }

        const token = authHeader.substring(7);
        const decodedToken = await admin.auth().verifyIdToken(token);
        const userId = decodedToken.uid;

        console.log(`Creating Xendit invoice for user: ${userId}`);

        // Get Xendit config from Firestore
        const configDoc = await admin
            .firestore()
            .collection('system_config')
            .doc('payment_xendit')
            .get();

        if (!configDoc.exists) {
            res.status(500).json({ error: 'Xendit config not found' });
            return;
        }

        const config = configDoc.data();
        const xenditApiKey = config.api_key;
        const xenditMode = config.mode || 'SANDBOX';

        if (!xenditApiKey) {
            res.status(500).json({ error: 'Xendit API key not configured' });
            return;
        }

        // Get request payload
        const payload = req.body;
        const externalId = payload.external_id;
        const amount = payload.amount;
        const description = payload.description;
        const bookingData = payload.metadata?.booking_data;

        // Validate
        if (!externalId || !amount || !description) {
            res.status(400).json({ error: 'Missing required fields' });
            return;
        }

        console.log(`Xendit mode: ${xenditMode}, Amount: ${amount}, External ID: ${externalId}`);

        // Call Xendit API
        const xenditUrl = 'https://api.xendit.co';

        try {
            const response = await axios.post(`${xenditUrl}/v2/invoices`,
                {
                    external_id: externalId,
                    amount: amount,
                    currency: 'IDR',
                    payer_email: payload.payer_email || 'customer@snapspace.local',
                    description: description,
                    invoice_duration: payload.invoice_duration || 300,
                    items: [
                        {
                            name: 'Photobooth Session',
                            quantity: 1,
                            price: amount,
                        },
                    ],
                    metadata: payload.metadata || {},
                },
                {
                    auth: {
                        username: xenditApiKey,
                        password: '',
                    },
                    headers: {
                        'Content-Type': 'application/json',
                    },
                }
            );

            const invoiceData = response.data;

            console.log(`Xendit invoice created: ${invoiceData.id}`);

            // Save invoice metadata to Firestore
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
                        xendit_amount: amount,
                        xendit_created_at: admin.firestore.FieldValue.serverTimestamp(),
                        xendit_expires_at: invoiceData.expiry_date,
                        booking_data: bookingData,
                        created_by: userId,
                    },
                    { merge: true }
                );

            // Return response
            res.status(200).json({
                id: invoiceData.id,
                invoice_url: invoiceData.invoice_url,
                external_id: externalId,
                amount: amount,
                status: invoiceData.status,
                expiry_date: invoiceData.expiry_date,
            });
        } catch (xenditError) {
            console.error('Xendit API error:', xenditError.response?.data || xenditError.message);

            if (xenditError.response?.status === 400) {
                res.status(400).json({
                    error: 'Invalid Xendit request',
                    details: xenditError.response.data,
                });
            } else {
                res.status(500).json({
                    error: 'Xendit API error',
                    message: xenditError.message,
                });
            }
        }
    } catch (error) {
        console.error('Error creating invoice:', error);
        res.status(500).json({
            error: 'Failed to create invoice',
            message: error.message,
        });
    }
});

/**
 * HTTP Cloud Function untuk handle Xendit Webhook
 * 
 * Setup di Xendit Dashboard:
 * - URL: https://region-projectId.cloudfunctions.net/handleXenditWebhook
 * - Events: invoice.paid, invoice.expired, invoice.failed
 * - Verification Token: Save ke system_config/payment_xendit
 */
exports.handleXenditWebhook = functions.https.onRequest(async (req, res) => {
    if (req.method !== 'POST') {
        res.status(405).json({ error: 'Method not allowed' });
        return;
    }

    try {
        // Verify webhook token
        const webhookToken = req.headers['x-xendit-webhook-token'];

        const configDoc = await admin
            .firestore()
            .collection('system_config')
            .doc('payment_xendit')
            .get();

        if (!configDoc.exists) {
            console.warn('Config not found for webhook verification');
            res.status(401).json({ error: 'Unauthorized' });
            return;
        }

        const expectedToken = configDoc.data().webhook_token;

        if (webhookToken !== expectedToken) {
            console.warn('Invalid webhook token:', webhookToken);
            res.status(401).json({ error: 'Unauthorized' });
            return;
        }

        const data = req.body;
        const invoiceId = data.id;
        const externalId = data.external_id;
        const status = data.status;

        console.log(
            `Xendit webhook: Invoice ${invoiceId} (${externalId}) status = ${status}`
        );

        // Update payment record
        if (externalId) {
            const paymentRef = admin
                .firestore()
                .collection('payments')
                .doc(externalId);

            await paymentRef.set(
                {
                    xendit_status: status,
                    xendit_paid_amount: data.paid_amount,
                    xendit_webhook_received_at: admin.firestore.FieldValue.serverTimestamp(),
                },
                { merge: true }
            );

            // Update booking status based on payment status
            const paymentDoc = await paymentRef.get();
            const bookingId = paymentDoc.data()?.bookingId;

            if (bookingId) {
                if (status === 'PAID' || status === 'SETTLED') {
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

                    console.log(`Booking ${bookingId} approved`);
                } else if (status === 'EXPIRED' || status === 'FAILED') {
                    // Update booking ke rejected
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

                    console.log(`Booking ${bookingId} rejected (${status})`);
                }
            }
        }

        res.status(200).json({ acknowledged: true });
    } catch (error) {
        console.error('Error handling webhook:', error);
        res.status(500).json({
            error: 'Failed to process webhook',
            message: error.message,
        });
    }
});

/**
 * Scheduled Cloud Function untuk expire unpaid invoices
 * Runs every 1 minute
 */
exports.expireUnpaidInvoices = functions.pubsub
    .schedule('every 1 minutes')
    .onRun(async (context) => {
        try {
            const now = new Date();
            const fiveMinutesAgo = new Date(now.getTime() - 5 * 60000);

            // Find pending payments past expiry time
            const expiredPayments = await admin
                .firestore()
                .collection('payments')
                .where('status', '==', 'PENDING')
                .where('expires_at', '<', fiveMinutesAgo)
                .get();

            console.log(`Found ${expiredPayments.docs.length} expired invoices`);

            for (const doc of expiredPayments.docs) {
                const paymentData = doc.data();
                const bookingId = paymentData.bookingId;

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
            console.error('Error in expireUnpaidInvoices:', error);
            return null;
        }
    });
