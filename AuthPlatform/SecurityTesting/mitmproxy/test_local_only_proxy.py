from types import SimpleNamespace

from mitmproxy import http

from local_only_proxy import LocalOnlyProxy


def make_flow(host: str) -> SimpleNamespace:
    request = SimpleNamespace(host=host)
    return SimpleNamespace(request=request, response=None)


def test_allows_localhost_target():
    flow = make_flow("localhost")
    LocalOnlyProxy().request(flow)
    assert flow.response is None


def test_allows_ipv4_loopback_target():
    flow = make_flow("127.0.0.1")
    LocalOnlyProxy().request(flow)
    assert flow.response is None


def test_allows_ipv6_loopback_target():
    flow = make_flow("::1")
    LocalOnlyProxy().request(flow)
    assert flow.response is None


def test_blocks_external_target():
    flow = make_flow("login.microsoftonline.com")
    LocalOnlyProxy().request(flow)
    assert isinstance(flow.response, http.Response)
    assert flow.response.status_code == 403


def test_blocks_lookalike_hostname():
    flow = make_flow("localhost.attacker.example")
    LocalOnlyProxy().request(flow)
    assert isinstance(flow.response, http.Response)
    assert flow.response.status_code == 403
