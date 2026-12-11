#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ARTEX 0.4.8 (Go 1.27.0, linux-x64) 授权码闸门绕过补丁

原理
----
授权校验全部收敛到一个函数：

    github.com/Autumn-27/artex/server.(*Manager).LicenseState

它返回一个 112 字节结构体（ABI0：结果区恒在入口 8(%rsp)），
第 0 字节是 Active(bool)。三个消费方都读它：
  * server.(*Manager).requireLicense   —— 所有需要授权的 API 网关
  * server.(*Manager).licenseActive    —— 2 秒缓存后转调它
  * server.(*Server).licenseStatus     —— GET /api/license/status 的 JSON 源
另外反篡改自检（IntegrityViolated / hostileToolScan / AnomalyTripped）与
Ed25519 验签 licensing.Verify 都在它内部调用。

因此把该函数整体替换成存根：清零结果结构 + Active=1 + ret，
所有下游闸门同时放行，且反篡改检查不再执行。

补丁后行为
----------
1. 不再需要 license.dat；
2. 不再校验设备指纹 / MAC / 到期日；
3. 反调试与完整性自检随函数一并失效。

用法
----
    python patch_artex.py <输入 artex> <输出 artex> [--check]

--check 只校验不改写（确认输入是否为预期的 0.4.8 构建）。
"""
import hashlib
import struct
import sys
import os

TARGET_VA = 0x113A8E0          # server.(*Manager).LicenseState
FUNC_SIZE = 0x8E0              # 0x113B1C0 - 0x113A8E0
KNOWN_SHA256 = "95820ea1a678d12b616a1fdd4adf03946d1b97a25a0f11faa44c50d2f8b07b44"

# 存根：xor eax,eax; 清 0x08..0x78 共 15 个 qword（结果区 0x78 字节）;
#       movb $1,0x08(%rsp) 置 Active=true; ret
#
# 结果区布局（ABI0，结果基址恒为入口 8(%rsp)）：
#   0x08 + 0x00  Active  bool
#   0x08 + 0x08  Machine string   (16B)
#   0x08 + 0x18  MAC     string   (16B)
#   0x08 + 0x28  Devices int
#   0x08 + 0x30  ...     (其余字段)
#   0x08 + 0x70  Reason  string 尾部 —— 必须清到 0x78 才不留栈垃圾
# 接收者(receiver)位于入口 0x80(%rsp)，正好在结果区之外，不会被覆盖。
STUB = bytearray(b"\x31\xc0")                                  # xor eax,eax
for off in range(0x08, 0x80, 0x08):
    STUB += b"\x48\x89\x44\x24" + bytes([off])                  # mov %rax,off(%rsp)
STUB += b"\xc6\x44\x24\x08\x01"                                # movb $0x1,0x08(%rsp)
STUB += b"\xc3"                                                # ret


def vaddr_to_off(data, va):
    """ELF64 程序头映射：vaddr -> 文件偏移"""
    e_phoff = struct.unpack_from("<Q", data, 0x20)[0]
    e_phentsize = struct.unpack_from("<H", data, 0x36)[0]
    e_phnum = struct.unpack_from("<H", data, 0x38)[0]
    for i in range(e_phnum):
        o = e_phoff + i * e_phentsize
        p_type = struct.unpack_from("<I", data, o)[0]
        if p_type != 1:  # PT_LOAD
            continue
        p_offset = struct.unpack_from("<Q", data, o + 8)[0]
        p_vaddr = struct.unpack_from("<Q", data, o + 16)[0]
        p_filesz = struct.unpack_from("<Q", data, o + 32)[0]
        if p_vaddr <= va < p_vaddr + p_filesz:
            return p_offset + (va - p_vaddr)
    raise SystemExit("vaddr 0x%x 不在任何 PT_LOAD 段内" % va)


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    src, dst = sys.argv[1], sys.argv[2]
    check_only = "--check" in sys.argv

    data = bytearray(open(src, "rb").read())
    sha = hashlib.sha256(data).hexdigest()
    print("输入: %s" % src)
    print("大小: %d 字节" % len(data))
    print("SHA256: %s" % sha)
    if sha == KNOWN_SHA256:
        print("构建鉴定: 与已知 ARTEX 0.4.8 linux-x64 构建一致")
    else:
        print("构建鉴定: 与已知哈希不同（可能是另一构建，继续按特征校验）")

    if data[:4] != b"\x7fELF":
        raise SystemExit("不是 ELF 文件")
    if data[4] != 2 or data[5] != 1:
        raise SystemExit("不是 ELF64 小端")

    off = vaddr_to_off(data, TARGET_VA)
    print("LicenseState 文件偏移: 0x%x (VA 0x%x)" % (off, TARGET_VA))

    # 特征校验：函数开头应为 Go 栈检查 lea -0x78(%rsp),%r12 / cmp 0x10(%r14),%rsp
    # 这 10 字节同时锁定「栈帧 0x78」这一 ABI0 结果区布局前提
    orig = bytes(data[off:off + 16])
    print("原始前 16 字节: %s" % orig.hex(" "))
    expect = bytes.fromhex("4c8d642488" "4d3b6610")   # lea -0x78(%rsp),%r12 ; cmp 0x10(%r14),%rsp
    if orig[:len(expect)] != expect:
        raise SystemExit("特征不匹配：此处不是预期的 LicenseState，停止打补丁")
    print("特征校验: 通过（Go 函数序言 + 0x78 栈帧）")

    new = bytearray(data[off:off + FUNC_SIZE])
    new[:len(STUB)] = STUB
    # 其余字节保持原样（不可达），避免无谓改动扩大差异面
    patched = bytearray(data)
    patched[off:off + FUNC_SIZE] = new

    print("补丁长度: %d 字节 (0x%x)" % (len(STUB), len(STUB)))
    print("补丁内容: %s" % STUB.hex(" "))
    diff = sum(1 for a, b in zip(data, patched) if a != b)
    print("改动字节数: %d" % diff)

    if check_only:
        print("\n[--check] 未写出文件")
        return 0

    open(dst, "wb").write(patched)
    try:
        os.chmod(dst, 0o755)
    except OSError:
        pass
    print("\n已写出: %s" % dst)
    print("新 SHA256: %s" % hashlib.sha256(patched).hexdigest())
    return 0


if __name__ == "__main__":
    sys.exit(main())
