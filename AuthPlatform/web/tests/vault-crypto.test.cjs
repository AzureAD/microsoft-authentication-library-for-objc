const test = require("node:test");
const assert = require("node:assert/strict");
const {webcrypto} = require("node:crypto");
const {createVaultCrypto} = require("../vault-crypto.js");

function memoryStore() {
  const values = new Map();
  return {
    get: async () => values.get("master-key"),
    set: async value => { values.set("master-key", value); },
    has: async () => values.has("master-key")
  };
}

test("WebCrypto vault envelopes round-trip and match the native iOS format", async () => {
  const store = memoryStore();
  const vault = createVaultCrypto(store, webcrypto);
  const created = await vault.createKey();
  assert.equal(created.recoveryPackage.version, 1);
  assert.equal(Buffer.from(created.recoveryCode.replace(/-/g, "+").replace(/_/g, "/"), "base64").length, 32);

  const credential = {service:"Example.COM", username:"alice@example.com", password:"correct horse battery staple"};
  const envelope = await vault.sealCredential(credential);
  assert.equal(envelope.formatVersion, 1);
  assert.equal(envelope.clientItemID, await vault.stableItemID("example.com", "alice@example.com"));
  assert.equal(Buffer.from(envelope.nonce, "base64").length, 12);
  assert.equal(Buffer.from(envelope.authenticationTag, "base64").length, 16);
  assert.deepEqual(await vault.openCredential(envelope), {
    service:"example.com", username:"alice@example.com", password:"correct horse battery staple"
  });
});

test("recovery code and package restore the same key on another browser", async () => {
  const first = createVaultCrypto(memoryStore(), webcrypto);
  const created = await first.createKey();
  const envelope = await first.sealCredential({service:"example.org",username:"bob",password:"secret"});

  const second = createVaultCrypto(memoryStore(), webcrypto);
  await second.restoreKey(created.recoveryCode, created.recoveryPackage);
  assert.deepEqual(await second.openCredential(envelope), {service:"example.org",username:"bob",password:"secret"});
});

test("incorrect recovery code and tampered AES-GCM envelopes are rejected", async () => {
  const source = createVaultCrypto(memoryStore(), webcrypto);
  const created = await source.createKey();
  const target = createVaultCrypto(memoryStore(), webcrypto);
  await assert.rejects(target.restoreKey("wrong-recovery-code", created.recoveryPackage), /incorrect|invalid/i);

  const envelope = await source.sealCredential({service:"example.net",username:"carol",password:"secret"});
  const tampered = {...envelope, ciphertext:(envelope.ciphertext[0] === "A" ? "B" : "A") + envelope.ciphertext.slice(1)};
  await assert.rejects(source.openCredential(tampered), /authentication/i);
});

test("stable credential IDs are case-insensitive and deterministic", async () => {
  const vault = createVaultCrypto(memoryStore(), webcrypto);
  assert.equal(await vault.stableItemID("EXAMPLE.COM", "Alice"), await vault.stableItemID("example.com", "alice"));
  assert.notEqual(await vault.stableItemID("example.com", "alice"), await vault.stableItemID("example.com", "bob"));
});
