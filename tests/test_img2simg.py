#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""img2simg.py 的回归测试：重点是"连续零块"必须正确合并。

历史 bug：早期版本用 for 迭代次数当块计数，合并连续零块时一次迭代消耗多块，
循环跑到 EOF 后仍继续迭代，把 EOF 当成零块补写，最终 sparse 的块总数
（951,279）远超头部声明（524,288）——fastboot 会直接拒绝刷写。
原来的往返测试只用了单个孤立零块，恰好绕过了这个分支。

用法: python3 tests/test_img2simg.py
"""
import os
import random
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, '..', 'scripts', 'img2simg.py')
BLK = 4096
FAIL = 0


def check(name, cond, detail=''):
    global FAIL
    if cond:
        print('  PASS %s' % name)
    else:
        FAIL += 1
        print('  FAIL %s  %s' % (name, detail))


def decode(path):
    """把 sparse 解回 raw，同时返回头部块数与各 chunk 块数之和。"""
    with open(path, 'rb') as f:
        magic, _, _, _, _, blksz, total, chunks, _ = struct.unpack(
            '<IHHHHIIII', f.read(28))
        assert magic == 0xED26FF3A, 'magic 不对: %x' % magic
        parts = []
        nsum = 0
        bad_tsz = []
        for ci in range(chunks):
            t, _, n, tsz = struct.unpack('<HHII', f.read(12))
            # total_sz 是「整个 chunk 的字节数」，必须含 12 字节 chunk 头：
            #   RAW=12+n*blksize   DONT_CARE=12   FILL/CRC=16
            want = {0xCAC1: 12 + n * blksz, 0xCAC2: 16,
                    0xCAC3: 12, 0xCAC4: 16}.get(t)
            if want is not None and tsz != want:
                bad_tsz.append((ci, hex(t), n, tsz, want))
            nsum += n
            if t == 0xCAC1:
                parts.append(f.read(n * blksz))
            elif t == 0xCAC2:
                fill = f.read(4)
                parts.append(fill * (n * blksz // 4))
            elif t == 0xCAC3:
                parts.append(bytes(n * blksz))
            elif t == 0xCAC4:
                f.read(4)
                parts.append(bytes(n * blksz))
            else:
                raise AssertionError('未知 chunk 0x%x' % t)
    return total, nsum, b''.join(parts), os.path.getsize(path), bad_tsz


def rand(n):
    return bytes(random.getrandbits(8) for _ in range(n))


def main():
    random.seed(20261215)
    cases = {
        '全零': b'\0' * BLK * 300,
        '全非零': rand(BLK * 300),
        '长零+短非零+长零': (b'\0' * BLK * 150 + rand(BLK * 10) + b'\0' * BLK * 140),
        '零/非零交错': b''.join(
            (b'\0' * BLK if i % 3 else bytes([i % 251]) * BLK) for i in range(400)),
        '末尾全零': rand(BLK * 50) + b'\0' * BLK * 99,
        '末尾非整块': rand(BLK * 20 + 1234),
        '单块零': b'\0' * BLK,
        '单块非零': rand(BLK),
    }

    tmp = tempfile.mkdtemp()
    raw = os.path.join(tmp, 'c.raw')
    sp = os.path.join(tmp, 'c.sparse')
    try:
        for name, data in cases.items():
            print('== %s ==' % name)
            with open(raw, 'wb') as f:
                f.write(data)
            r = subprocess.run([sys.executable, TOOL, raw, sp],
                               capture_output=True, text=True)
            check('%s: 转换成功' % name, r.returncode == 0, r.stderr[-200:])
            if r.returncode:
                continue
            total, nsum, dec, _, bad_tsz = decode(sp)
            exp = (len(data) + BLK - 1) // BLK
            # 三项都必须相等：头部块数、各 chunk 累计块数、文件实际块数
            check('%s: 头部块数=%d' % (name, exp), total == exp, 'total=%d' % total)
            check('%s: chunk 块数之和与头部一致' % name, nsum == total,
                  'nsum=%d total=%d' % (nsum, total))
            check('%s: 数据还原一致' % name,
                  dec.rstrip(b'\0') == data.rstrip(b'\0'))
            # 回归：total_sz 漏算 12 字节头会让 fastboot 报
            # "Invalid sparse file format at data block" 直接拒刷
            check('%s: 每个 chunk 的 total_sz 正确' % name, not bad_tsz,
                  str(bad_tsz[:3]))
    finally:
        for p in (raw, sp):
            if os.path.exists(p):
                os.unlink(p)
        os.rmdir(tmp)

    print()
    if FAIL:
        print('失败 %d 项' % FAIL)
        return 1
    print('全部通过')
    return 0


if __name__ == '__main__':
    sys.exit(main())
