"""A loopback-only mitmproxy addon for AuthPlatform security testing.

This addon deliberately does not inspect, print, persist, or export request
bodies, cookies, authorization headers, or query strings.
"""
from mitmproxy import http


_ALLOWED_HOSTNAMES = {"localhost", "127.0.0.1", "::1"}


def _is_loopback(host: str) -> bool:
    # mitmproxy's connection host is used rather than trusting a caller-supplied
    # URL or Host header alone. Exact hostname matching avoids suffix tricks.
    return host.lower().rstrip(".") in _ALLOWED_HOSTNAMES


class LocalOnlyProxy:
    def request(self, flow: http.HTTPFlow) -> None:
        request = flow.request
        if not _is_loopback(request.host):
            flow.response = http.Response.make(
                403,
                b"Blocked: AuthPlatform test proxy only permits loopback targets.\n",
                {"Content-Type": "text/plain; charset=utf-8"},
            )

    # Intentionally no response hook: response bodies and Set-Cookie values
    # are never inspected or logged by this addon.


addons = [LocalOnlyProxy()]
