(function (root) {
  "use strict";

  const FORMAT_VERSION = 1;
  const RECOVERY_INFO = new TextEncoder().encode("AuthPlatform vault recovery v1");
  const DB_NAME = "authplatform-vault-v1";
  const STORE_NAME = "keys";
  const MASTER_KEY_ID = "master-key";
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();

  function bytesToBase64(bytes) {
    let binary = "";
    for (let i = 0; i < bytes.length; i += 0x8000) {
      binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
    }
    return btoa(binary);
  }

  function base64ToBytes(value) {
    const binary = atob(value);
    return Uint8Array.from(binary, character => character.charCodeAt(0));
  }

  function base64URLToBytes(value) {
    const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
    return base64ToBytes(normalized + "=".repeat((4 - normalized.length % 4) % 4));
  }

  function bytesToBase64URL(bytes) {
    return bytesToBase64(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
  }

  function createIndexedDBStore() {
    function open() {
      return new Promise((resolve, reject) => {
        if (!root.indexedDB) return reject(new Error("This browser cannot persist the vault key securely."));
        const request = root.indexedDB.open(DB_NAME, 1);
        request.onupgradeneeded = () => request.result.createObjectStore(STORE_NAME);
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error || new Error("Vault key storage could not be opened."));
        request.onblocked = () => reject(new Error("Vault key storage is blocked by another open tab."));
      });
    }
    async function run(mode, action) {
      const db = await open();
      try {
        return await new Promise((resolve, reject) => {
          const tx = db.transaction(STORE_NAME, mode);
          const store = tx.objectStore(STORE_NAME);
          const request = action(store);
          let result;
          if (request) {
            request.onsuccess = () => { result = request.result; };
            request.onerror = () => reject(request.error || new Error("Vault key storage operation failed."));
          }
          tx.oncomplete = () => resolve(result);
          tx.onerror = () => reject(tx.error || new Error("Vault key storage transaction failed."));
          tx.onabort = () => reject(tx.error || new Error("Vault key storage transaction was aborted."));
        });
      } finally {
        db.close();
      }
    }
    return {
      get: () => run("readonly", store => store.get(MASTER_KEY_ID)),
      set: key => run("readwrite", store => store.put(key, MASTER_KEY_ID)),
      has: async () => Boolean(await run("readonly", store => store.getKey(MASTER_KEY_ID)))
    };
  }

  function createVaultCrypto(storage = createIndexedDBStore(), webCrypto = root.crypto) {
    if (!webCrypto?.subtle || !webCrypto?.getRandomValues) {
      throw new Error("WebCrypto is required to use the encrypted password vault.");
    }

    async function deriveWrappingKey(recoveryCode, salt) {
      // Match the native iOS HKDF input exactly: UTF-8 bytes of the recovery-code string.
      if (typeof recoveryCode !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(recoveryCode)) {
        throw new Error("The recovery code is invalid.");
      }
      const recoveryBytes = encoder.encode(recoveryCode);
      const material = await webCrypto.subtle.importKey("raw", recoveryBytes, "HKDF", false, ["deriveKey"]);
      return webCrypto.subtle.deriveKey(
        {name:"HKDF", hash:"SHA-256", salt, info:RECOVERY_INFO},
        material,
        {name:"AES-GCM", length:256},
        false,
        ["encrypt", "decrypt"]
      );
    }

    async function importMasterKey(raw) {
      if (raw.byteLength !== 32) throw new Error("The vault master key is invalid.");
      const key = await webCrypto.subtle.importKey("raw", raw, {name:"AES-GCM"}, false, ["encrypt", "decrypt"]);
      await storage.set(key);
      return key;
    }

    async function masterKey() {
      const key = await storage.get();
      if (!key) throw new Error("This browser has no vault key. Create a new vault or restore it with your recovery details.");
      return key;
    }

    async function stableItemID(service, username) {
      const identity = `${service.toLowerCase()}\u0000${username.toLowerCase()}`;
      const digest = new Uint8Array(await webCrypto.subtle.digest("SHA-256", encoder.encode(identity)));
      const bytes = digest.slice(0, 16);
      bytes[6] = (bytes[6] & 0x0f) | 0x50;
      bytes[8] = (bytes[8] & 0x0f) | 0xa0;
      const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
      return `${hex.slice(0,8)}-${hex.slice(8,12)}-${hex.slice(12,16)}-${hex.slice(16,20)}-${hex.slice(20)}`;
    }

    async function createKey() {
      if (await storage.has(MASTER_KEY_ID)) throw new Error("A vault key already exists in this browser. Restore is not allowed to overwrite it.");
      const rawMaster = webCrypto.getRandomValues(new Uint8Array(32));
      const recoveryCode = bytesToBase64URL(webCrypto.getRandomValues(new Uint8Array(32)));
      const salt = webCrypto.getRandomValues(new Uint8Array(16));
      const nonce = webCrypto.getRandomValues(new Uint8Array(12));
      const wrappingKey = await deriveWrappingKey(recoveryCode, salt);
      const sealed = new Uint8Array(await webCrypto.subtle.encrypt(
        {name:"AES-GCM", iv:nonce, additionalData:RECOVERY_INFO, tagLength:128},
        wrappingKey,
        rawMaster
      ));
      const ciphertext = sealed.slice(0, -16);
      const authenticationTag = sealed.slice(-16);
      const recoveryPackage = {
        version:FORMAT_VERSION,
        salt:bytesToBase64(salt),
        nonce:bytesToBase64(nonce),
        ciphertext:bytesToBase64(ciphertext),
        authenticationTag:bytesToBase64(authenticationTag)
      };
      await importMasterKey(rawMaster);
      rawMaster.fill(0);
      return {recoveryCode, recoveryPackage};
    }

    async function restoreKey(recoveryCode, recoveryPackage) {
      if (await storage.has(MASTER_KEY_ID)) throw new Error("A vault key already exists in this browser. It will not be overwritten.");
      if (!recoveryPackage || recoveryPackage.version !== FORMAT_VERSION) throw new Error("The recovery package version is invalid or unsupported.");
      const salt = base64ToBytes(recoveryPackage.salt || "");
      const nonce = base64ToBytes(recoveryPackage.nonce || "");
      const ciphertext = base64ToBytes(recoveryPackage.ciphertext || "");
      const tag = base64ToBytes(recoveryPackage.authenticationTag || "");
      if (salt.length !== 16 || nonce.length !== 12 || tag.length !== 16 || ciphertext.length !== 32) {
        throw new Error("The recovery package is invalid or incomplete.");
      }
      const wrappingKey = await deriveWrappingKey(recoveryCode, salt);
      const sealed = new Uint8Array(ciphertext.length + tag.length);
      sealed.set(ciphertext);
      sealed.set(tag, ciphertext.length);
      let rawMaster;
      try {
        rawMaster = new Uint8Array(await webCrypto.subtle.decrypt(
          {name:"AES-GCM", iv:nonce, additionalData:RECOVERY_INFO, tagLength:128},
          wrappingKey,
          sealed
        ));
      } catch {
        throw new Error("The recovery code is incorrect or the recovery package was changed.");
      }
      await importMasterKey(rawMaster);
      rawMaster.fill(0);
    }

    async function sealCredential(credential) {
      if (!credential || typeof credential.service !== "string" || !credential.service.trim() ||
          typeof credential.username !== "string" || !credential.username.trim() ||
          typeof credential.password !== "string" || !credential.password) {
        throw new Error("Enter a website, username, and password.");
      }
      const service = credential.service.trim().toLowerCase();
      const username = credential.username;
      const clientItemID = await stableItemID(service, username);
      const aad = encoder.encode(`AuthPlatform.vault.item.v1:${clientItemID}`);
      const nonce = webCrypto.getRandomValues(new Uint8Array(12));
      const plaintext = encoder.encode(JSON.stringify({service, username, password:credential.password}));
      const sealed = new Uint8Array(await webCrypto.subtle.encrypt(
        {name:"AES-GCM", iv:nonce, additionalData:aad, tagLength:128},
        await masterKey(),
        plaintext
      ));
      return {
        clientItemID,
        ciphertext:bytesToBase64(sealed.slice(0, -16)),
        nonce:bytesToBase64(nonce),
        authenticationTag:bytesToBase64(sealed.slice(-16)),
        formatVersion:FORMAT_VERSION
      };
    }

    async function openCredential(envelope) {
      if (!envelope || envelope.formatVersion !== FORMAT_VERSION) throw new Error("This vault item format is unsupported.");
      const nonce = base64ToBytes(envelope.nonce || "");
      const ciphertext = base64ToBytes(envelope.ciphertext || "");
      const tag = base64ToBytes(envelope.authenticationTag || "");
      if (nonce.length !== 12 || tag.length !== 16) throw new Error("This encrypted vault item is malformed.");
      const sealed = new Uint8Array(ciphertext.length + tag.length);
      sealed.set(ciphertext);
      sealed.set(tag, ciphertext.length);
      const aad = encoder.encode(`AuthPlatform.vault.item.v1:${envelope.clientItemID.toLowerCase()}`);
      let plaintext;
      try {
        plaintext = await webCrypto.subtle.decrypt(
          {name:"AES-GCM", iv:nonce, additionalData:aad, tagLength:128},
          await masterKey(),
          sealed
        );
      } catch {
        throw new Error("The vault item failed authentication and was not opened.");
      }
      const value = JSON.parse(decoder.decode(plaintext));
      if (typeof value.service !== "string" || typeof value.username !== "string" || typeof value.password !== "string") {
        throw new Error("The decrypted vault item has an invalid credential shape.");
      }
      return value;
    }

    return Object.freeze({hasKey:() => storage.has(MASTER_KEY_ID), createKey, restoreKey, sealCredential, openCredential, stableItemID});
  }

  const api = Object.freeze({createVaultCrypto});
  root.AuthPlatformVaultCrypto = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : window);
