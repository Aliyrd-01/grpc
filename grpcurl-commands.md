# grpcurl commands for Lunu gRPC collection (dev)

Assumptions:

- Target is reachable via port-forward: `localhost:31334`
- Plaintext gRPC (no TLS): `-plaintext`
- Output defaults: `-emit-defaults`

If server **has reflection enabled**, you can run commands without `-proto`/`-import-path`.

## Quick reflection check

```bash
grpcurl -plaintext localhost:31334 list
```

- If this prints services, reflection is ON.
- If it fails, you must provide `.proto` files (see section **No reflection** below).

---

## exchange_flows.v1.ExchangeFlowsService

### CreateRun
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"sourceAsset":"BTC","targetAsset":"USDC","amount":{"value":"AAAAAAAAAAAAAAAAAAAAAA=="},"clientKind":"CLIENT_KIND_PAYMENTS"}' \
  localhost:31334 exchange_flows.v1.ExchangeFlowsService/CreateRun
```

### GetRun
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"id":{"value":"AAAAAAAAAAAAAAAAAAAAAA=="}}' \
  localhost:31334 exchange_flows.v1.ExchangeFlowsService/GetRun
```

### CreateSimulation
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"sourceAsset":"BTC","targetAsset":"USDC","amount":"100.00","amountKind":"AMOUNT_KIND_SOURCE","clientKind":"CLIENT_KIND_PAYMENTS"}' \
  localhost:31334 exchange_flows.v1.ExchangeFlowsService/CreateSimulation
```

### GetSimulation
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"id":{"value":"AAAAAAAAAAAAAAAAAAAAAA=="}}' \
  localhost:31334 exchange_flows.v1.ExchangeFlowsService/GetSimulation
```

---

## payment_invoices.v1.PaymentInvoicesService

Port: `localhost:1033` (namespace: `payment-invoices-dev`)

### CreateInvoice (Test)

**Pre-request Script** (генерирует свежие UUID и Decimal base64):
```javascript
function b64(bytes) {
  return Buffer.from(bytes).toString('base64');
}

function uuidToB64(uuidStr) {
  const hex = uuidStr.replace(/-/g, '');
  const bytes = [];
  for (let i = 0; i < 32; i += 2) {
    bytes.push(parseInt(hex.slice(i, i + 2), 16));
  }
  // Swap to match Rust uuid.as_bytes() order
  const swapped = [
    bytes[3], bytes[2], bytes[1], bytes[0],
    bytes[5], bytes[4],
    bytes[7], bytes[6],
    ...bytes.slice(8, 16)
  ];
  return b64(swapped);
}

function decimalToB64(value, scale) {
  // rust_decimal serialize: 16 bytes (lo, mid, hi, flags as i32 LE)
  const lo = Math.floor(value * Math.pow(10, scale));
  const flags = (scale << 16);
  const buf = Buffer.alloc(16);
  buf.writeInt32LE(lo, 0);
  buf.writeInt32LE(0, 4);
  buf.writeInt32LE(0, 8);
  buf.writeInt32LE(flags, 12);
  return b64(buf);
}

// Fixed values
pm.environment.set('account_id_b64', uuidToB64('019ac576-96b4-73c0-ae8a-4fbe08e42648'));
pm.environment.set('customer_id_b64', uuidToB64('3bf71145-aa8f-45ba-9cd5-b68772057d2e'));

// Fresh per run
pm.environment.set('inv_id_b64', uuidToB64(pm.variables.replaceIn('{{$guid}}')));
pm.environment.set('order_id_b64', uuidToB64(pm.variables.replaceIn('{{$guid}}')));

// Decimals
pm.environment.set('amount_b64', decimalToB64(12, 0));
pm.environment.set('fee_retailer_b64', decimalToB64(0.01, 2));
pm.environment.set('fee_customer_b64', decimalToB64(0.005, 3));
```

**Message**:
```json
{
  "id": { "value": "{{inv_id_b64}}" },
  "order_id": { "value": "{{order_id_b64}}" },
  "account_id": { "value": "{{account_id_b64}}" },
  "customer_id": { "value": "{{customer_id_b64}}" },
  "source_asset": { "symbol": "BTC" },
  "target_asset": { "symbol": "USD" },
  "expires_at": { "value": "2026-12-31T23:59:59Z" },
  "amount": { "target": { "value": "{{amount_b64}}" } },
  "fee_config": {
    "fee_retailer_percent": { "value": "{{fee_retailer_b64}}" },
    "fee_customer_percent": { "value": "{{fee_customer_b64}}" }
  }
}
```

**Tests** (проверка структуры и параметров, без проверки value):
```javascript
pm.test("Response has required fields", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData).to.have.property('id');
  pm.expect(jsonData).to.have.property('order_id');
  pm.expect(jsonData).to.have.property('account_id');
  pm.expect(jsonData).to.have.property('customer_id');
  pm.expect(jsonData).to.have.property('source_asset');
  pm.expect(jsonData).to.have.property('target_asset');
  pm.expect(jsonData).to.have.property('amount');
  pm.expect(jsonData).to.have.property('pending');
});

pm.test("source_asset is BTC", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData.source_asset.symbol).to.eql("BTC");
});

pm.test("target_asset is USD", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData.target_asset.symbol).to.eql("USD");
});

pm.test("amount has target field", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData.amount).to.have.property('target');
  pm.expect(jsonData.amount.target).to.have.property('value');
});

pm.test("status is pending.created", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData.pending).to.have.property('created');
});

// Save invoice ID for next requests
pm.environment.set('created_invoice_id', pm.response.json().id.value);
```

### GetInvoice

**Message**:
```json
{
  "id": { "value": "{{created_invoice_id}}" }
}
```

**Tests**:
```javascript
pm.test("Response has required fields", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData).to.have.property('id');
  pm.expect(jsonData).to.have.property('order_id');
  pm.expect(jsonData).to.have.property('account_id');
  pm.expect(jsonData).to.have.property('customer_id');
  pm.expect(jsonData).to.have.property('source_asset');
  pm.expect(jsonData).to.have.property('target_asset');
  pm.expect(jsonData).to.have.property('amount');
});

pm.test("source_asset is BTC", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData.source_asset.symbol).to.eql("BTC");
});

pm.test("target_asset is USD", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData.target_asset.symbol).to.eql("USD");
});
```

### CancelInvoice

**Message**:
```json
{
  "id": { "value": "{{created_invoice_id}}" }
}
```

**Tests**:
```javascript
pm.test("CancelInvoice returns success", function () {
  pm.response.to.have.status('OK');
});

pm.test("Response has invoice id", function () {
  const jsonData = pm.response.json();
  pm.expect(jsonData).to.have.property('id');
});
```

---

## crypto_exchanges.v1.CryptoExchangesService

### GetBalance
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"asset":"BTC","kind":"EXCHANGE_KIND_BINANCE_SPOT"}' \
  localhost:31334 crypto_exchanges.v1.CryptoExchangesService/GetBalance
```

### GetExchangeKindInfos
```bash
grpcurl -plaintext -emit-defaults \
  -d '{}' \
  localhost:31334 crypto_exchanges.v1.CryptoExchangesService/GetExchangeKindInfos
```

---

## oracle_pool.v1.OraclePoolService

### Subscribe
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"taskId":"test-task-1","currency":"BTC","network":"BTC","amount":"0.001","toAddress":"tb1q...","callbackUrl":"http://localhost/callback","timeoutBlockchainSec":600}' \
  localhost:31334 oracle_pool.v1.OraclePoolService/Subscribe
```

### Unsubscribe
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"taskId":"test-task-1","network":"BTC"}' \
  localhost:31334 oracle_pool.v1.OraclePoolService/Unsubscribe
```

### TaskFoundByReserve
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"taskId":"test-task-1"}' \
  localhost:31334 oracle_pool.v1.OraclePoolService/TaskFoundByReserve
```

### GetTransaction
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"network":"BTC","transactionHash":"0x..."}' \
  localhost:31334 oracle_pool.v1.OraclePoolService/GetTransaction
```

---

## templates.common.EmailService (email-sender)

### Send
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"recipient":"test@example.com"}' \
  localhost:31334 templates.common.EmailService/Send
```

## templates.c2f.EmailService (email-sender)

### Send
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"recipient":"a.sirotenko@lunu.io","to_any_custom_basic":{"subject":"Test Common","html":"<b>Test Common</b>","text":"Hi Test Common"}}' \
  localhost:31334 templates.c2f.EmailService/Send
```

## templates.f2c.EmailService (email-sender)

### Send
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"recipient":"test@example.com"}' \
  localhost:31334 templates.f2c.EmailService/Send
```

---

## orders.v1.OrdersService

### HealthCheck
```bash
grpcurl -plaintext -emit-defaults \
  -d '{}' \
  localhost:31334 orders.v1.OrdersService/HealthCheck
```

### CreateOrder
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"idempotenceKey":"test-idemp-1","merchantId":"test-merchant","sourceType":"SOURCE_TYPE_WIDGET","sourceId":"test-source","assetCode":"EUR","amount":"10.00","amountSide":"AMOUNT_SIDE_INPUT","allowedPaymentCurrencyCodes":["EUR"],"description":"test order","ttlSeconds":600}' \
  localhost:31334 orders.v1.OrdersService/CreateOrder
```

### GetOrderMetaById
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"orderId":"test-order-id"}' \
  localhost:31334 orders.v1.OrdersService/GetOrderMetaById
```

### GetOrderMetaLegacyByOldId
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"legacyOrderOldId":"test-legacy-old-id"}' \
  localhost:31334 orders.v1.OrdersService/GetOrderMetaLegacyByOldId
```

### ImportOrders
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"orders":[]}' \
  localhost:31334 orders.v1.OrdersService/ImportOrders
```

---

## kyc_sumsub.KycSumsub

### GenerateWebSdkLink
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"userId":"test-user","level":"basic-kyc-level"}' \
  localhost:31334 kyc_sumsub.KycSumsub/GenerateWebSdkLink
```

### CreateApplicant
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"userId":"test-user","level":"basic-kyc-level","firstName":"John","lastName":"Doe","dateOfBirth":"1990-01-01","country":"DE","startVerification":false}' \
  localhost:31334 kyc_sumsub.KycSumsub/CreateApplicant
```

### GenerateAccessToken
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"userId":"test-user","level":"basic-kyc-level"}' \
  localhost:31334 kyc_sumsub.KycSumsub/GenerateAccessToken
```

### GetApplicant
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"userId":"test-user"}' \
  localhost:31334 kyc_sumsub.KycSumsub/GetApplicant
```

### ResetApplicant
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"userId":"test-user"}' \
  localhost:31334 kyc_sumsub.KycSumsub/ResetApplicant
```

### HandleSumsubWebhook
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"rawBody":"","digestHeader":""}' \
  localhost:31334 kyc_sumsub.KycSumsub/HandleSumsubWebhook
```

---

## file_storage.FileStorage

### CreateFile
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"objectKey":"kyc/test/file.txt","bucket":"KYC","file":""}' \
  localhost:31334 file_storage.FileStorage/CreateFile
```

### GetFile
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"objectKey":"kyc/test/file.txt","bucket":"KYC"}' \
  localhost:31334 file_storage.FileStorage/GetFile
```

### DeleteFile
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"objectKeys":["kyc/test/file.txt"],"bucket":"KYC"}' \
  localhost:31334 file_storage.FileStorage/DeleteFile
```

### ListFiles
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"prefix":"kyc/test/","bucket":"KYC"}' \
  localhost:31334 file_storage.FileStorage/ListFiles
```

---

## email_verification.EmailVerificationService

### RequestVerification
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"taskId":"test-task","email":"test@example.com"}' \
  localhost:31334 email_verification.EmailVerificationService/RequestVerification
```

### VerifyCode
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"taskId":"test-task","code":"000000"}' \
  localhost:31334 email_verification.EmailVerificationService/VerifyCode
```

### GetStatus
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"taskId":"test-task"}' \
  localhost:31334 email_verification.EmailVerificationService/GetStatus
```

---

## geoip_data.v1.GeoipDataService

### GetIpAddressInfo
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"ip":"8.8.8.8"}' \
  localhost:31334 geoip_data.v1.GeoipDataService/GetIpAddressInfo
```

---

## soc_tg.v1.SocTgService

### SendMessage
```bash
grpcurl -plaintext -emit-defaults \
  -d '{"chatId":0,"messageText":"test","skipStuckReply":true}' \
  localhost:31334 soc_tg.v1.SocTgService/SendMessage
```

---

## service_skeleton.ServiceSkeleton

No RPC methods defined.

---

## No reflection: how to run with .proto

If reflection is disabled, you must provide correct `.proto` sources and import paths.

Example pattern:

```bash
grpcurl -plaintext -emit-defaults \
  -import-path "<folder-with-protos>" \
  -proto "<root.proto>" \
  -d '{}' \
  localhost:31334 <package.Service>/<Method>
```

Proto locations in this repo (examples):

- exchange-flows:
  - `backend/services/exchange-flows/exchange-flows-types/proto/exchange_flows/v1/exchange_flows.proto`
- payment-invoices:
  - `backend/services/payment-invoices/payment-invoices-types/proto/payment_invoices_v1.proto`
- crypto-exchanges:
  - `backend/services/crypto-exchanges/crypto-exchanges-types/proto/crypto_exchanges/v1/service.proto`
- oracle-pool:
  - `backend/services/oracle-pool/oracle-pool-types/proto/oracle_pool_v1.proto`
- orders:
  - `backend/services/orders/orders-types/proto/orders.proto`
- kyc-sumsub:
  - `backend/services/kyc-sumsub/kyc-sumsub-types/proto/kyc_sumsub.proto`
- file-storage:
  - `backend/services/file-storage/file-storage-types/proto/file_storage.proto`
- email-verification:
  - `backend/services/email-verification/email-verification-types/proto/email_verification.proto`
- geoip-data:
  - `backend/services/geoip-data/geoip-data-types/proto/geoip_data.proto`
- soc-tg:
  - `backend/services/soc-tg/soc-tg-types/proto/soc_tg_v1.proto`
- email-sender templates (snapshots):
  - `backend/services/email-sender/email-sender-types/tests/snapshots/proto_build/common.proto`
  - `backend/services/email-sender/email-sender-types/tests/snapshots/proto_build/c2f.proto`
  - `backend/services/email-sender/email-sender-types/tests/snapshots/proto_build/f2c.proto`

