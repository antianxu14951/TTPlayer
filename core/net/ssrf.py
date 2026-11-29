"""SSRF 防护：只允许公网 http(s) 目标。

用户可添加任意采集站 / 规则 URL，因此所有外发请求必须先过这里。
校验分两层：先做字面量检查，再解析 DNS 检查解析出的每个 IP，
防止 ``localtest.me`` 这类 DNS 指向 127.0.0.1 的绕过。
"""
from __future__ import annotations

import ipaddress
import socket
from urllib.parse import urlparse


class UnsafeUrlError(ValueError):
    """目标地址不安全。"""


_BLOCKED_NETWORKS = tuple(
    ipaddress.ip_network(cidr)
    for cidr in (
        "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
        "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
        "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24",
        "203.0.113.0/24", "224.0.0.0/4", "240.0.0.0/4",
        "::/128", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8",
    )
)


def _ip_is_blocked(ip: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    if ip.is_unspecified or ip.is_loopback or ip.is_link_local or ip.is_reserved:
        return True
    if ip.is_multicast:
        return True
    if ip.version == 6 and ip.ipv4_mapped is not None:
        return _ip_is_blocked(ip.ipv4_mapped)
    return any(ip in net for net in _BLOCKED_NETWORKS if net.version == ip.version)


def validate_public_url(url: str, *, allow_local: bool = False) -> str:
    """校验 URL 并返回规范化后的字符串。

    ``allow_local`` 仅供本地代理服务自己回调自身时使用，用户提供的源 URL
    永远不能开启这个开关。
    """
    if not isinstance(url, str) or not url.strip():
        raise UnsafeUrlError("地址为空")
    try:
        parts = urlparse(url.strip())
    except ValueError as exc:
        raise UnsafeUrlError(f"地址无法解析：{exc}") from exc
    if parts.scheme.lower() not in ("http", "https"):
        raise UnsafeUrlError("仅支持 http / https 协议")
    if not parts.hostname:
        raise UnsafeUrlError("地址缺少主机名")
    if parts.username or parts.password:
        raise UnsafeUrlError("地址不允许包含用户名或密码")

    host = parts.hostname
    try:
        literal = ipaddress.ip_address(host.strip("[]"))
    except ValueError:
        literal = None

    addresses: list[ipaddress.IPv4Address | ipaddress.IPv6Address] = []
    if literal is not None:
        addresses.append(literal)
    elif not allow_local:
        try:
            infos = socket.getaddrinfo(host, parts.port or (443 if parts.scheme == "https" else 80),
                                       type=socket.SOCK_STREAM)
        except OSError as exc:
            raise UnsafeUrlError(f"域名解析失败：{exc}") from exc
        for info in infos:
            try:
                addresses.append(ipaddress.ip_address(info[4][0]))
            except ValueError:
                raise UnsafeUrlError("域名解析出非法地址") from None
        if not addresses:
            raise UnsafeUrlError("域名没有可用地址")

    if not allow_local and any(_ip_is_blocked(ip) for ip in addresses):
        raise UnsafeUrlError("目标地址指向内网或保留网段，已拒绝")
    return url.strip()


def is_public_url(url: str) -> bool:
    """布尔版校验，用于快速过滤。"""
    try:
        validate_public_url(url)
        return True
    except UnsafeUrlError:
        return False
