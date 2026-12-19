import { createClient } from "@workos-inc/authkit-js";

// The public WorkOS client ID is supplied by the API capabilities endpoint.
// The server-only WorkOS API key is never included in this browser bundle.
window.AuthPlatformWorkOS = Object.freeze({ createClient });
