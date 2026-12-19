(() => {
  "use strict";
  const DEFAULT_API = "https://authplatform-api.onrender.com";
  const $ = id => document.getElementById(id);
  const status = $("status");
  const sessionStatus = $("session-status");
  const apiInput = $("api-base");
  let apiBase = DEFAULT_API;
  let session = null;
  let resetToken = null;
  let oidcPopup = null;
  let workosClient = null;
  let workosAuthenticated = false;
  let serviceReady = false;
  let ephemeralDeviceRecord = null;
  let deviceKeyPersistent = false;
  let vaultCrypto = null;
  let editingVaultID = null;
  try { vaultCrypto = window.AuthPlatformVaultCrypto?.createVaultCrypto() || null; } catch {}

  function show(message, kind = "") {
    status.textContent = message;
    status.className = "status" + (kind ? " " + kind : "");
    if (sessionStatus) {
      sessionStatus.textContent = message;
      sessionStatus.className = "status" + (kind ? " " + kind : "");
    }
  }
  function normalizedBase(value) {
    const url = new URL(value);
    if (url.protocol !== "https:" && !["localhost", "127.0.0.1"].includes(url.hostname)) throw new Error("The API URL must use HTTPS.");
    if (url.username || url.password || url.search || url.hash) throw new Error("Enter an API URL without credentials, query, or fragment.");
    return url.href.replace(/\/$/, "");
  }
  const endpoint = path => apiBase + path;
  const DEVICE_DB = "authplatform-device-v1";
  const DEVICE_STORE = "keys";
  function openDeviceDB() {
    return new Promise((resolve,reject) => {
      const opening = indexedDB.open(DEVICE_DB,1);
      opening.onupgradeneeded = () => opening.result.createObjectStore(DEVICE_STORE);
      opening.onsuccess = () => resolve(opening.result);
      opening.onerror = () => reject(opening.error);
    });
  }
  async function deviceRecord() {
    if (!window.indexedDB) return ephemeralDeviceRecord;
    let db;
    try {
      db = await openDeviceDB();
      const stored = await new Promise((resolve,reject) => {
        const tx = db.transaction(DEVICE_STORE,"readonly");
        const get = tx.objectStore(DEVICE_STORE).get("current");
        get.onsuccess = () => resolve(get.result || null);
        get.onerror = () => reject(get.error);
        tx.onabort = () => reject(tx.error || new Error("Device-key storage was unavailable."));
      });
      if (stored) {
        deviceKeyPersistent = true;
        return stored;
      }
      return ephemeralDeviceRecord;
    } catch (error) {
      if (ephemeralDeviceRecord) return ephemeralDeviceRecord;
      throw error;
    } finally {
      db?.close();
    }
  }
  async function saveDeviceRecord(record) {
    // Keep the non-extractable CryptoKey live for this page even when browser storage is blocked.
    ephemeralDeviceRecord = record;
    if (!window.indexedDB) {
      deviceKeyPersistent = false;
      return false;
    }
    let db;
    try {
      db = await openDeviceDB();
      await new Promise((resolve,reject) => {
        const tx = db.transaction(DEVICE_STORE,"readwrite");
        try {
          tx.objectStore(DEVICE_STORE).put(record,"current");
        } catch (error) {
          reject(error);
          return;
        }
        tx.oncomplete = resolve;
        tx.onerror = () => reject(tx.error);
        tx.onabort = () => reject(tx.error || new Error("Device-key storage was aborted."));
      });
      deviceKeyPersistent = true;
      return true;
    } catch (error) {
      if (["DataCloneError","SecurityError","InvalidStateError","QuotaExceededError","NotAllowedError","UnknownError","AbortError"].includes(error?.name)) {
        deviceKeyPersistent = false;
        return false;
      }
      throw error;
    } finally {
      db?.close();
    }
  }
  async function signDeviceRequest(path, method, body, record) {
    const timestamp = String(Math.floor(Date.now()/1000));
    const nonceBytes = crypto.getRandomValues(new Uint8Array(24));
    const nonce = base64URLFromBuffer(nonceBytes);
    const requestURL = new URL(endpoint(path));
    const pathname = requestURL.pathname + (requestURL.search || "");
    const bodyDigest = await crypto.subtle.digest("SHA-256",new TextEncoder().encode(body || ""));
    const bodyHash = Array.from(new Uint8Array(bodyDigest),byte=>byte.toString(16).padStart(2,"0")).join("");
    const payload = method.toUpperCase() + "\n" + pathname.split("?")[0] + "\n" + (requestURL.search ? requestURL.search.slice(1) : "") + "\n" + timestamp + "\n" + nonce + "\n" + bodyHash;
    const signature = await crypto.subtle.sign({name:"ECDSA",hash:"SHA-256"},record.privateKey,new TextEncoder().encode(payload));
    return {
      "X-AuthPlatform-Device-Nonce":nonce,
      "X-AuthPlatform-Device-Timestamp":timestamp,
      "X-AuthPlatform-Device-Signature":base64URLFromBuffer(signature)
    };
  }
  async function request(path, options = {}) {
    const method = (options.method || "GET").toUpperCase();
    let deviceHeaders = {};
    if (session?.deviceBindingID) {
      const record = await deviceRecord();
      if (!record?.privateKey) throw new Error("This session is device-bound, but its private key is unavailable. Sign out and re-enroll this device.");
      deviceHeaders = await signDeviceRequest(path,method,options.body || "",record);
    }
    const response = await fetch(endpoint(path), {
      ...options,
      method,
      headers: {Accept:"application/json", ...(options.body ? {"Content-Type":"application/json"} : {}), ...(session?.accessToken ? {Authorization:"Bearer " + session.accessToken} : {}), ...deviceHeaders, ...(options.headers || {})},
      cache:"no-store", credentials:"omit", redirect:"error"
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok) { const error = new Error(body.reason || body.message || ("Request failed (HTTP " + response.status + ").")); error.status = response.status; throw error; }
    return body;
  }
  async function authenticatedRequest(path, options = {}) {
    try { return await request(path, options); }
    catch (error) {
      if (!session?.refreshToken || error.status !== 401) throw error;
      const rotated = await request("/v1/auth/refresh", {method:"POST", body:JSON.stringify({refreshToken:session.refreshToken})});
      session = {...session, ...rotated};
      return await request(path, options);
    }
  }
  async function checkService() {
    // Capabilities is the readiness check needed by this UI. Do not serialize
    // the first paint behind /health: on a sleeping API instance that probe
    // can consume the entire cold-start window before the useful request runs.
    show("Connecting to AuthPlatform…");
    try {
      const capabilities = await request("/v1/auth/capabilities");
      serviceReady = true;
      const methods = capabilities.methods || [];
      show("Connected · " + methods.join(" · "), "success");
      $("passkey-sign-in").disabled = !methods.includes("webauthn-passkey") || !window.PublicKeyCredential || !navigator.credentials;
      $("oidc-actions").hidden = !(capabilities.microsoftSpaClientID || methods.includes("microsoft-oidc") || methods.includes("openai-oidc"));
      $("microsoft-sign-in").hidden = !capabilities.microsoftSpaClientID && !methods.includes("microsoft-oidc");
      $("openai-sign-in").hidden = !methods.includes("openai-oidc");
      $("workos-sign-in").hidden = !capabilities.workosClientID || !methods.includes("workos-authkit");
      if (capabilities.workosClientID && methods.includes("workos-authkit")) {
        await initializeWorkOS(capabilities.workosClientID);
      }
      if (capabilities.microsoftSpaClientID && window.AuthPlatformMSAL) {
        await completeMicrosoftRedirect(capabilities.microsoftSpaClientID);
      }
    } catch (error) {
      serviceReady = false;
      $("passkey-sign-in").disabled = true;
      show("API unavailable: " + error.message + " Check API URL and exact-origin CORS.", "error");
    }
  }
  function setBusy(form, busy) { form.querySelectorAll("button").forEach(button => button.disabled = busy); }
  function view(name) {
    ["login","register","forgot","reset","verify"].forEach(key => $(key+"-form").hidden = key !== name);
    $("register-switch").hidden = name !== "login";
  }
  document.querySelectorAll("[data-view]").forEach(button => button.addEventListener("click", () => view(button.dataset.view)));
  function bytesFromBase64URL(value) {
    const base64 = value.replace(/-/g,"+").replace(/_/g,"/") + "=".repeat((4 - value.length % 4) % 4);
    const raw = atob(base64);
    return Uint8Array.from(raw, char => char.charCodeAt(0));
  }
  function base64URLFromBuffer(buffer) {
    const bytes = new Uint8Array(buffer);
    let binary = "";
    bytes.forEach(byte => binary += String.fromCharCode(byte));
    return btoa(binary).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/,"");
  }
  function credentialDescriptor(item) {
    return {...item, id:bytesFromBase64URL(item.id)};
  }
  function creationOptions(publicKey) {
    return {
      ...publicKey,
      challenge:bytesFromBase64URL(publicKey.challenge),
      user:{...publicKey.user, id:bytesFromBase64URL(publicKey.user.id)},
      excludeCredentials:(publicKey.excludeCredentials || []).map(credentialDescriptor)
    };
  }
  function requestOptions(publicKey) {
    return {...publicKey, challenge:bytesFromBase64URL(publicKey.challenge), allowCredentials:(publicKey.allowCredentials || []).map(credentialDescriptor)};
  }
  function serializeCredential(credential, ceremony) {
    const response = credential.response;
    const result = {
      id:credential.id,
      rawId:base64URLFromBuffer(credential.rawId),
      type:credential.type,
      response:{clientDataJSON:base64URLFromBuffer(response.clientDataJSON)}
    };
    if (ceremony === "registration") result.response.attestationObject = base64URLFromBuffer(response.attestationObject);
    else {
      result.response.authenticatorData = base64URLFromBuffer(response.authenticatorData);
      result.response.signature = base64URLFromBuffer(response.signature);
      result.response.userHandle = response.userHandle ? base64URLFromBuffer(response.userHandle) : null;
    }
    return result;
  }
  async function acceptSession(result) {
    session = {...result};
    $("password").value = "";
    $("auth-panel").hidden = true;
    $("session-panel").hidden = false;
    await loadProfile();
    try { await initializeVault(); }
    catch (error) { show("Signed in, but the encrypted vault could not be opened: " + error.message, "error"); return; }
    show("Signed in successfully. Your encrypted vault is ready; enroll this browser to bind the session to this device.", "success");
  }

  async function verifyPasskeyForDeviceBinding() {
    if (!window.PublicKeyCredential || !navigator.credentials) {
      throw new Error("Passkey verification requires a supported browser on a secure HTTPS origin.");
    }
    const options = await authenticatedRequest("/v1/devices/binding/passkey/options",{method:"POST",body:"{}"});
    const credential = await navigator.credentials.get({publicKey:requestOptions(options.publicKey)});
    if (!credential) throw new Error("Passkey verification was cancelled.");
    const result = await authenticatedRequest("/v1/devices/binding/passkey/verify",{
      method:"POST",
      body:JSON.stringify({
        challengeID:options.challengeID,
        credential:serializeCredential(credential,"authentication")
      })
    });
    show(result.message || "Passkey verified.","success");
  }
  async function enrollThisDevice() {
    if (!crypto?.subtle) throw new Error("This browser does not support secure device-key cryptography.");
    const challenge = await request("/v1/devices/binding/challenge",{method:"POST",body:"{}"});
    let record = await deviceRecord();
    let keyPersisted = Boolean(record && deviceKeyPersistent);
    if (!record?.privateKey || !record?.publicKey || !record?.deviceID) {
      const pair = await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},false,["sign","verify"]);
      const publicBytes = await crypto.subtle.exportKey("raw",pair.publicKey);
      record = {
        deviceID:crypto.randomUUID().replace(/-/g,""),
        deviceName:(/iPhone|iPad|Macintosh|Android|Windows|Linux/.exec(navigator.userAgent)?.[0] || "Web browser") + " · AuthPlatform",
        privateKey:pair.privateKey,
        publicKey:base64URLFromBuffer(publicBytes)
      };
      keyPersisted = await saveDeviceRecord(record);
    }
    const signature = await crypto.subtle.sign({name:"ECDSA",hash:"SHA-256"},record.privateKey,new TextEncoder().encode(challenge.challenge));
    const binding = await request("/v1/devices/binding/verify",{method:"POST",body:JSON.stringify({
      challengeID:challenge.challengeID,challenge:challenge.challenge,deviceID:record.deviceID,
      deviceName:record.deviceName,publicKey:record.publicKey,signature:base64URLFromBuffer(signature)
    })});
    session.deviceBindingID = binding.id;
    return {...binding,keyPersisted};
  }
  async function loadDevices() {
    const devices = await authenticatedRequest("/v1/devices");
    const list = $("device-list");
    list.replaceChildren();
    if (!devices.length) { const empty=document.createElement("p"); empty.className="hint"; empty.textContent="No devices enrolled yet."; list.append(empty); return; }
    devices.forEach(device => {
      const item=document.createElement("div"); item.className="device-item";
      const info=document.createElement("div");
      const name=document.createElement("strong"); name.textContent=device.deviceName;
      const meta=document.createElement("p"); meta.className="hint"; meta.textContent=device.keyAlgorithm+" · "+(device.lastUsedAt ? "Last used "+new Date(device.lastUsedAt).toLocaleString() : "Registered");
      info.append(name,meta);
      const revoke=document.createElement("button"); revoke.type="button"; revoke.className="secondary"; revoke.textContent="Revoke";
      revoke.addEventListener("click",async()=>{
        if(!confirm("Revoke this device and all sessions bound to it?")) return;
        revoke.disabled=true;
        try { await authenticatedRequest("/v1/devices/"+encodeURIComponent(device.id),{method:"DELETE"}); if(session?.deviceBindingID===device.id) { session=null; $("session-panel").hidden=true; $("auth-panel").hidden=false; show("This device was revoked. Sign in again."); } else { await loadDevices(); } }
        catch(error){show(error.message,"error");revoke.disabled=false;}
      });
      item.append(info,revoke); list.append(item);
    });
  }
  async function loadProfile() {
    const profile = await authenticatedRequest("/v1/users/me");
    $("session-info").textContent = profile.email + " · " + (profile.emailVerified ? "Verified email" : "Email not verified");
  }

  function clearVaultView() {
    $("vault-list").replaceChildren();
    $("vault-form").reset();
    editingVaultID = null;
    $("vault-form-heading").textContent = "Add a password";
    $("vault-save").textContent = "Save encrypted password";
    $("vault-cancel-edit").hidden = true;
    $("vault-content").hidden = true;
    $("vault-recovery-display").hidden = true;
    $("vault-key-setup").hidden = true;
  }

  async function initializeVault() {
    if (!vaultCrypto) throw new Error("Secure browser cryptography is unavailable.");
    const hasKey = await vaultCrypto.hasKey();
    $("vault-key-setup").hidden = hasKey;
    $("vault-recovery-display").hidden = true;
    $("vault-content").hidden = !hasKey;
    if (hasKey) await loadVault();
  }

  async function loadVault() {
    if (!vaultCrypto || !await vaultCrypto.hasKey()) throw new Error("Create or restore your vault key first.");
    const records = await authenticatedRequest("/v1/vault/items");
    const active = records.filter(record => !record.isDeleted);
    const decrypted = await Promise.all(active.map(async record => ({
      clientItemID:record.clientItemID,
      credential:await vaultCrypto.openCredential(record)
    })));
    const list = $("vault-list");
    list.replaceChildren();
    if (!decrypted.length) {
      const empty = document.createElement("p");
      empty.className = "vault-empty";
      empty.textContent = "Your encrypted vault is empty. Add your first password above.";
      list.append(empty);
      return;
    }
    decrypted.forEach(({clientItemID,credential}) => {
      const item = document.createElement("article");
      item.className = "vault-item";
      const service = document.createElement("strong");
      service.textContent = credential.service;
      const username = document.createElement("p");
      username.textContent = credential.username;
      const secret = document.createElement("p");
      secret.className = "vault-secret";
      secret.textContent = "••••••••••••";
      const actions = document.createElement("div");
      actions.className = "vault-item-actions";
      const reveal = document.createElement("button");
      reveal.type = "button";
      reveal.className = "secondary";
      reveal.textContent = "Reveal";
      reveal.addEventListener("click", () => {
        const visible = reveal.textContent === "Hide";
        secret.textContent = visible ? "••••••••••••" : credential.password;
        reveal.textContent = visible ? "Reveal" : "Hide";
      });
      const edit = document.createElement("button");
      edit.type = "button";
      edit.className = "secondary";
      edit.textContent = "Edit";
      edit.addEventListener("click", () => {
        editingVaultID = clientItemID;
        $("vault-service").value = credential.service;
        $("vault-username").value = credential.username;
        $("vault-password").value = credential.password;
        $("vault-form-heading").textContent = "Update password";
        $("vault-save").textContent = "Save encrypted changes";
        $("vault-cancel-edit").hidden = false;
        $("vault-service").focus();
      });
      const remove = document.createElement("button");
      remove.type = "button";
      remove.className = "danger";
      remove.textContent = "Delete";
      remove.addEventListener("click", async () => {
        if (!confirm("Delete this saved password from your synced vault?")) return;
        remove.disabled = true;
        try {
          await authenticatedRequest("/v1/vault/items/" + encodeURIComponent(clientItemID), {method:"DELETE"});
          await loadVault();
          show("Password deleted from the encrypted vault.", "success");
        } catch (error) {
          show(error.message, "error");
          remove.disabled = false;
        }
      });
      actions.append(reveal, edit, remove);
      item.append(service, username, secret, actions);
      list.append(item);
    });
  }

  $("vault-create-key").addEventListener("click", async () => {
    const button = $("vault-create-key");
    button.disabled = true;
    try {
      const created = await vaultCrypto.createKey();
      $("vault-recovery-code-output").value = created.recoveryCode;
      $("vault-recovery-package-output").value = JSON.stringify(created.recoveryPackage, null, 2);
      $("vault-key-setup").hidden = true;
      $("vault-recovery-display").hidden = false;
      show("Vault key created. Save both recovery details before continuing.", "success");
    } catch (error) { show(error.message, "error"); }
    finally { button.disabled = false; }
  });

  $("vault-restore-form").addEventListener("submit", async event => {
    event.preventDefault();
    const form = event.currentTarget;
    setBusy(form, true);
    try {
      const packageValue = JSON.parse($("vault-recovery-package").value);
      await vaultCrypto.restoreKey($("vault-recovery-code").value.trim(), packageValue);
      $("vault-key-setup").hidden = true;
      $("vault-content").hidden = false;
      await loadVault();
      show("Vault restored and encrypted records authenticated.", "success");
      form.reset();
    } catch (error) { show(error.message, "error"); }
    finally { setBusy(form, false); }
  });

  $("vault-recovery-confirm").addEventListener("change", event => {
    $("vault-recovery-continue").disabled = !event.currentTarget.checked;
  });
  $("vault-recovery-continue").addEventListener("click", async () => {
    if (!$("vault-recovery-confirm").checked) return;
    $("vault-recovery-display").hidden = true;
    $("vault-content").hidden = false;
    try { await loadVault(); show("Encrypted vault is ready.", "success"); }
    catch (error) { show(error.message, "error"); }
  });
  $("vault-copy-recovery-code").addEventListener("click", async () => {
    try { await navigator.clipboard.writeText($("vault-recovery-code-output").value); show("Recovery code copied.", "success"); }
    catch { show("Copy was blocked. Select and copy the recovery code manually.", "error"); }
  });
  $("vault-copy-recovery-package").addEventListener("click", async () => {
    try { await navigator.clipboard.writeText($("vault-recovery-package-output").value); show("Recovery package copied.", "success"); }
    catch { show("Copy was blocked. Select and copy the recovery package manually.", "error"); }
  });
  $("vault-form").addEventListener("submit", async event => {
    event.preventDefault();
    const form = event.currentTarget;
    setBusy(form, true);
    const previousID = editingVaultID;
    try {
      const envelope = await vaultCrypto.sealCredential({
        service:$("vault-service").value,
        username:$("vault-username").value,
        password:$("vault-password").value
      });
      await authenticatedRequest("/v1/vault/items", {method:"POST", body:JSON.stringify(envelope)});
      if (previousID && previousID.toLowerCase() !== envelope.clientItemID.toLowerCase()) {
        await authenticatedRequest("/v1/vault/items/" + encodeURIComponent(previousID), {method:"DELETE"});
      }
      form.reset();
      editingVaultID = null;
      $("vault-form-heading").textContent = "Add a password";
      $("vault-save").textContent = "Save encrypted password";
      $("vault-cancel-edit").hidden = true;
      await loadVault();
      show("Password encrypted and saved.", "success");
    } catch (error) { show(error.message, "error"); }
    finally { setBusy(form, false); }
  });
  $("vault-cancel-edit").addEventListener("click", () => {
    editingVaultID = null;
    $("vault-form").reset();
    $("vault-form-heading").textContent = "Add a password";
    $("vault-save").textContent = "Save encrypted password";
    $("vault-cancel-edit").hidden = true;
  });
  $("vault-sync").addEventListener("click", async () => {
    const button = $("vault-sync");
    button.disabled = true;
    try { await loadVault(); show("Encrypted vault refreshed.", "success"); }
    catch (error) { show(error.message, "error"); }
    finally { button.disabled = false; }
  });

  $("login-form").addEventListener("submit", async event => {
    event.preventDefault();
    const form = event.currentTarget; setBusy(form,true); show("Signing in…");
    try {
      const result = await request("/v1/auth/login",{method:"POST",body:JSON.stringify({email:$("email").value.trim(),password:$("password").value})});
      await acceptSession(result);
    } catch(error) { show(error.message,"error"); }
    finally { setBusy(form,false); }
  });
  $("register-form").addEventListener("submit", async event => {
    event.preventDefault(); const form=event.currentTarget; setBusy(form,true); show("Creating account…");
    try {
      const result=await request("/v1/auth/register",{method:"POST",body:JSON.stringify({email:$("new-email").value.trim(),password:$("new-password").value})});
      $("new-password").value="";
      show(result.emailVerificationRequired ? "Account created. Check your email to verify the account before signing in." : "Account created. You can now sign in.","success");
      view("login");
    } catch(error){show(error.message,"error");} finally{setBusy(form,false);}
  });
  $("resend-verification").addEventListener("click",async()=>{
    const email=$("email").value.trim();
    if(!email){show("Enter your email address first.","error");$("email").focus();return;}
    $("resend-verification").disabled=true;show("Requesting verification email…");
    try{const result=await request("/v1/auth/verification/request",{method:"POST",body:JSON.stringify({email})});show(result.message || "If the account exists and needs verification, an email will be sent.","success");}
    catch(error){show(error.message,"error");}
    finally{$("resend-verification").disabled=false;}
  });
  $("forgot-open").addEventListener("click",()=>view("forgot"));
  $("forgot-form").addEventListener("submit",async event=>{
    event.preventDefault();const form=event.currentTarget;setBusy(form,true);show("Requesting password reset…");
    try{const result=await request("/v1/auth/password/forgot",{method:"POST",body:JSON.stringify({email:$("forgot-email").value.trim()})});show(result.message || "If the account exists, reset instructions will be sent.","success");}
    catch(error){show(error.message,"error");}finally{setBusy(form,false);}
  });
  $("reset-form").addEventListener("submit",async event=>{
    event.preventDefault();if(!resetToken){show("Reset link token is missing. Open the complete link from your email.","error");return;}
    const form=event.currentTarget;setBusy(form,true);show("Updating password…");
    try{const result=await request("/v1/auth/password/reset",{method:"POST",body:JSON.stringify({token:resetToken,newPassword:$("reset-password").value})});$("reset-password").value="";resetToken=null;history.replaceState(null,"",location.pathname);view("login");show(result.message || "Password updated. Sign in again.","success");}
    catch(error){show(error.message,"error");}finally{setBusy(form,false);}
  });
  $("verify-form").addEventListener("submit",async event=>{
    event.preventDefault();const form=event.currentTarget;setBusy(form,true);show("Verifying email…");
    try{const result=await request("/v1/auth/verify-email",{method:"POST",body:JSON.stringify({token:$("verify-token").value.trim()})});history.replaceState(null,"",location.pathname);$("verify-token").value="";show(result.message || "Email verified. You can now sign in.","success");view("login");}
    catch(error){show(error.message,"error");}finally{setBusy(form,false);}
  });

  async function initializeWorkOS(clientID) {
    if (workosClient) return;
    if (!window.AuthPlatformWorkOS?.createClient) {
      $("workos-sign-in").hidden = true;
      throw new Error("WorkOS AuthKit browser SDK failed to load.");
    }
    workosClient = await window.AuthPlatformWorkOS.createClient(clientID, {
      redirectUri: new URL("/", window.location.origin).href
    });
    // AuthKit handles the authorization-code + PKCE callback and keeps its
    // own session according to WorkOS's browser SDK. Only its access token is
    // exchanged for a short-lived AuthPlatform session; no WorkOS secret is
    // ever delivered to this browser.
    let accessToken;
    try {
      accessToken = await workosClient.getAccessToken();
    } catch {
      // No WorkOS session is the normal signed-out state.
      return;
    }
    if (!accessToken || session) return;

    try {
      const response = await fetch(endpoint("/v1/auth/workos/exchange"), {
        method: "POST",
        headers: {Accept:"application/json", Authorization:"Bearer " + accessToken},
        cache:"no-store", credentials:"omit", redirect:"error"
      });
      const result = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(result.reason || result.message || "WorkOS session exchange failed.");
      workosAuthenticated = true;
      await acceptSession(result);
    } catch (error) {
      show("WorkOS session exchange failed: " + error.message, "error");
    }
  }

  async function startWorkOSSignIn() {
    if (!workosClient) {
      show("WorkOS sign-in is not configured on this AuthPlatform API.", "error");
      return;
    }
    $("workos-sign-in").disabled = true;
    show("Redirecting to secure WorkOS sign-in…");
    try {
      const url = await workosClient.getSignInUrl();
      window.location.assign(url);
    } catch (error) {
      show(error.message, "error");
      $("workos-sign-in").disabled = false;
    }
  }
  $("workos-sign-in").addEventListener("click", startWorkOSSignIn);

  function startOIDC(provider) {
    const popup = window.open(endpoint("/v1/oidc/" + provider + "/start"), "authplatform-" + provider, "popup,width=520,height=700");
    if (!popup) {
      show("Your browser blocked the sign-in window. Allow pop-ups for this site and try again.", "error");
      return;
    }
    oidcPopup = popup;
    show("Continue sign-in in the " + (provider === "microsoft" ? "Microsoft" : "OpenAI") + " window…");
  }
  async function startMicrosoftMSAL() {
    const button = $("microsoft-sign-in");
    button.disabled = true;
    show("Preparing secure Microsoft sign-in…");
    try {
      const challenge = await request("/v1/auth/microsoft/msal/challenge", {method:"POST", body:"{}"});
      const client = window.AuthPlatformMSAL.createClient({
        clientId: challenge.clientID,
        authority: challenge.authority,
        redirectUri: challenge.redirectURI,
        navigateToLoginRequestUrl: false
      });
      await client.initialize();
      await client.loginRedirect({
        scopes:["openid","profile","email"],
        nonce:challenge.nonce,
        state:challenge.state,
        prompt:"select_account"
      });
    } catch (error) {
      show("Microsoft sign-in could not start: " + error.message, "error");
      button.disabled = false;
    }
  }
  async function completeMicrosoftRedirect(clientID) {
    let client;
    try {
      client = window.AuthPlatformMSAL.createClient({
        clientId: clientID,
        authority:"https://login.microsoftonline.com/organizations",
        redirectUri:location.origin + location.pathname,
        navigateToLoginRequestUrl:false
      });
      await client.initialize();
      const result = await client.handleRedirectPromise();
      if (!result) return;
      if (!result.idToken || !result.state) throw new Error("Microsoft did not return a complete identity response.");
      show("Verifying Microsoft identity with AuthPlatform…");
      const auth = await request("/v1/auth/microsoft/msal/exchange", {
        method:"POST", body:JSON.stringify({state:result.state,idToken:result.idToken})
      });
      await acceptSession(auth);
      history.replaceState(null, "", location.pathname);
    } catch (error) {
      show("Microsoft sign-in could not be completed: " + error.message, "error");
    } finally {
      // The backend now owns the verified AuthPlatform session. Do not retain
      // Microsoft ID/access tokens in the tab cache after redirect processing.
      if (client) {
        try { await client.clearCache(); } catch {}
      }
    }
  }
  $("microsoft-sign-in").addEventListener("click", () => {
    if (window.AuthPlatformMSAL) startMicrosoftMSAL();
    else startOIDC("microsoft");
  });
  $("openai-sign-in").addEventListener("click", () => startOIDC("openai"));
  window.addEventListener("message", async event => {
    if (!oidcPopup || event.origin !== new URL(apiBase).origin || event.source !== oidcPopup) return;
    if (event.data?.type !== "authplatform:oidc-success" || !event.data.payload?.accessToken || !event.data.payload?.refreshToken) return;
    oidcPopup = null;
    try { await acceptSession(event.data.payload); }
    catch (error) { show("Identity sign-in completed, but profile loading failed: " + error.message, "error"); }
  });

  $("passkey-register").addEventListener("click",async()=>{
    if(!window.PublicKeyCredential || !navigator.credentials){show("Passkeys are not supported by this browser context.","error");return;}
    $("passkey-register").disabled=true;show("Preparing passkey registration…");
    try{
      const options=await authenticatedRequest("/v1/passkeys/registration/options",{method:"POST",body:"{}"});
      const credential=await navigator.credentials.create({publicKey:creationOptions(options.publicKey)});
      if(!credential) throw new Error("Passkey registration was cancelled.");
      await authenticatedRequest("/v1/passkeys/registration/verify",{method:"POST",body:JSON.stringify({challengeID:options.challengeID,credential:serializeCredential(credential,"registration")})});
      show("Passkey registered. You can now use it to sign in on this device or a synced device.","success");
    }catch(error){show(error.name==="NotAllowedError"?"Passkey setup was cancelled or timed out.":error.message,"error");}
    finally{$("passkey-register").disabled=false;}
  });
  $("passkey-sign-in").addEventListener("click",async()=>{
    if(!window.PublicKeyCredential || !navigator.credentials){show("Passkeys require a supported browser and a secure HTTPS origin.","error");return;}
    const email=$("email").value.trim();
    if(!email){show("Enter your email address first so AuthPlatform can find your registered passkeys.","error");$("email").focus();return;}
    $("passkey-sign-in").disabled=true;show("Looking up your passkey…");
    try{
      const options=await request("/v1/passkeys/authentication/options",{method:"POST",body:JSON.stringify({email})});
      const credential=await navigator.credentials.get({publicKey:requestOptions(options.publicKey)});
      if(!credential) throw new Error("Passkey sign-in was cancelled.");
      const result=await request("/v1/passkeys/authentication/verify",{method:"POST",body:JSON.stringify({challengeID:options.challengeID,credential:serializeCredential(credential,"authentication")})});
      await acceptSession(result);
    }catch(error){show(error.name==="NotAllowedError"?"Passkey sign-in was cancelled or timed out.":error.message,"error");}
    finally{$("passkey-sign-in").disabled=false;}
  });
  $("device-bind").addEventListener("click",async()=>{
    $("device-bind").disabled=true;show("Creating a cryptographic device key…");
    try {
      await verifyPasskeyForDeviceBinding();
      const binding=await enrollThisDevice();
      show(binding.keyPersisted
        ? "Device bound: "+binding.deviceName+". Future authenticated requests require a signature from this device key."
        : "Device bound for this page session. Your browser blocked secure key persistence, so sign in and bind again after closing this page.",
        "success");
      await loadProfile();
      await loadDevices();
    }
    catch(error){show(error.message,"error");}
    finally{$("device-bind").disabled=false;}
  });
  $("device-refresh").addEventListener("click",async()=>{try{await loadDevices();show("Device list refreshed.","success");}catch(error){show(error.message,"error");}});
  $("device-code-approve-form").addEventListener("submit",async event=>{
    event.preventDefault();
    const button=$("device-code-approve");
    const code=$("device-user-code").value.trim().toUpperCase();
    if(!session){show("Sign in before approving a device request.","error");return;}
    button.disabled=true;
    try{
      const result=await authenticatedRequest("/oauth/device/approve",{method:"POST",body:JSON.stringify({user_code:code})});
      $("device-code-approve-form").reset();
      show(result.message || "Device approved. Return to your CLI.","success");
    }catch(error){show(error.message,"error");}
    finally{button.disabled=false;}
  });
  $("device-code-deny").addEventListener("click",async()=>{
    const code=$("device-user-code").value.trim().toUpperCase();
    if(!session){show("Sign in before denying a device request.","error");return;}
    if(!code){show("Enter the device code first.","error");return;}
    $("device-code-deny").disabled=true;
    try{
      const result=await authenticatedRequest("/oauth/device/deny",{method:"POST",body:JSON.stringify({user_code:code})});
      $("device-code-approve-form").reset();
      show(result.message || "Device authorization denied.","success");
    }catch(error){show(error.message,"error");}
    finally{$("device-code-deny").disabled=false;}
  });

  $("profile-refresh").addEventListener("click",async()=>{try{await loadProfile();show("Profile refreshed.","success");}catch(error){show(error.message,"error");}});
  $("sign-out").addEventListener("click",async()=>{
    const current=session; $("sign-out").disabled=true;
    try{if(current?.refreshToken) await request("/v1/auth/logout",{method:"POST",body:JSON.stringify({refreshToken:current.refreshToken})});}
    catch(error){show("Server sign-out could not be confirmed: "+error.message,"error");}
    finally{
      session=null;clearVaultView();$("session-panel").hidden=true;$("auth-panel").hidden=false;$("login-form").reset();$("password").value="";$("sign-out").disabled=false;
      if(workosAuthenticated && workosClient){workosAuthenticated=false;try{workosClient.signOut({returnTo:new URL("/", location.origin).href});return;}catch(error){show("AuthPlatform session cleared; WorkOS sign-out needs attention: "+error.message,"error");return;}}
      show("Local session cleared. Sign in again when ready.");
    }
  });
  $("save-api").addEventListener("click",async()=>{
    try{apiBase=normalizedBase(apiInput.value.trim());apiInput.value=apiBase;session=null;$("session-panel").hidden=true;$("auth-panel").hidden=false;show("API URL updated for this page session. Checking service…");await checkService();}
    catch(error){show(error.message,"error");}
  });

  apiInput.value=apiBase;
  const params=new URLSearchParams(location.search);
  const reset=params.get("token");
  const deviceUserCode=params.get("user_code");
  if(deviceUserCode && $("device-user-code")) $("device-user-code").value=deviceUserCode.toUpperCase();
  if(params.get("flow")==="reset" && reset){resetToken=reset;view("reset");}
  else if(params.get("flow")==="verify" && params.get("token")){$("verify-token").value=params.get("token");view("verify");}
  checkService();
  if("serviceWorker" in navigator && location.protocol==="https:") window.addEventListener("load",()=>{navigator.serviceWorker.register("./sw.js",{updateViaCache:"none"}).then(registration=>registration.update()).catch(()=>{});});
})();