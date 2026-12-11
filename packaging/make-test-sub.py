#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""构造一个混合协议订阅，供端到端测试用。

用途：验证「SS / Trojan / VLESS 解析出的 clash 配置，mihomo 真的能接受」。
只解析对没用 —— 字段名写错（比如 vless 的 reality-opts、ss 的 plugin-opts）
mihomo 会启动失败或节点不可用，而解析器单测看不出来。

节点地址用 RFC5737 的文档保留段（192.0.2.x）和 example.com，
保证连不出去，但配置结构是真的。
"""
import base64
import io
import json
import os
import sys

def b64(s):
    return base64.b64encode(s.encode()).decode()

nodes = [
    # SS：现代写法 + ws 无关，走默认 tcp
    "ss://" + b64("aes-256-gcm:testpass1") + "@192.0.2.11:8388#SS-TCP-01",
    # SS：整段 base64（旧版）+ obfs 插件
    "ss://" + b64("chacha20-ietf-poly1305:testpass2@192.0.2.12:9443")
        + "?plugin=obfs-local%3Bobfs%3Dhttp%3Bobfs-host%3Dbing.com#SS-OBFS-02",
    # Trojan：ws + 自带 TLS（不带 security 参数，验证默认 tls）
    "trojan://trpass3@192.0.2.13:443?type=ws&path=%2Fws&host=cdn.example.com&sni=192.0.2.13#TROJAN-WS-03",
    # VLESS：reality + grpc
    "vless://aaaaaaaa-1111-2222-3333-444444444444@192.0.2.14:8443"
        + "?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome"
        + "&pbk=abcdefghijklmnopqrstuvwxyz0123456789ABCDEF&sid=aa11&type=grpc&serviceName=gsvc"
        + "#VLESS-REALITY-04",
    # VLESS：ws + tls
    "vless://bbbbbbbb-5555-6666-7777-888888888888@192.0.2.15:443"
        + "?encryption=none&security=tls&sni=192.0.2.15&type=ws&path=%2Fvl#VLESS-WS-05",
    # vmess：回归（v2rayN JSON）
    "vmess://" + b64(json.dumps({
        "v": "2", "ps": "VMESS-WS-06", "add": "192.0.2.16", "port": "443",
        "id": "cccccccc-9999-0000-1111-222222222222", "aid": "0",
        "net": "ws", "host": "cdn.example.com", "path": "/vm", "tls": "tls",
    }, ensure_ascii=False)),
]

plain = "\n".join(nodes)
sub = base64.b64encode(plain.encode()).decode()

out = os.path.join(os.environ.get("TEMP", "/tmp"), "test-sub.b64")
io.open(out, "w", encoding="utf-8").write(sub)
print("  已生成测试订阅: %s" % out)
print("  节点数: %d（SS×2 / Trojan×1 / VLESS×2 / vmess×1）" % len(nodes))
print()
print("  明文预览:")
for n in nodes:
    print("    %s" % n[:100])
