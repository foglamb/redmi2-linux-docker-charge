#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 ext4 原始镜像转成 Android sparse（fastboot 刷 userdata 需要 sparse）。

用法: python3 img2simg.py <raw ext4> <out sparse>

流式实现：只在内存里保留一个 1MB 窗口，2GB 镜像也不会吃爆内存
（红米 2 只有 1~2GB RAM，在手机上跑也不会 OOM）。
全零块写成 don't-care chunk，典型 rootfs 能压到原始的 1/3~1/4。
"""
import os
import struct
import sys

BLK = 4096
WINDOW_BLKS = 256          # 1MB 原始数据一个 raw chunk
MAGIC = 0xED26FF3A
ZERO = bytes(BLK)


def main(src, dst):
    size = os.path.getsize(src)
    total_blocks = (size + BLK - 1) // BLK
    chunks = 0
    with open(src, 'rb') as f, open(dst, 'wb') as out:
        out.write(b'\0' * 28)          # 头部占位，最后回填

        pending = []                   # 攒着的 raw 块
        pending_blks = 0

        def flush_raw():
            nonlocal chunks, pending, pending_blks
            if not pending:
                return
            payload = b''.join(pending)
            out.write(struct.pack('<HHII', 0xCAC1, 0, pending_blks, len(payload)))
            out.write(payload)
            chunks += 1
            pending = []
            pending_blks = 0

        for _ in range(total_blocks):
            blk = f.read(BLK)
            if len(blk) < BLK:
                blk = blk + bytes(BLK - len(blk))
            if blk == ZERO:
                flush_raw()
                # 合并连续零块；末尾不足一块的部分按零补齐后计入
                n = 1
                while True:
                    nxt = f.read(BLK)
                    if not nxt:
                        break
                    if len(nxt) < BLK:
                        nxt = nxt + bytes(BLK - len(nxt))
                    if nxt != ZERO:
                        # 不是零块：退回这一块，留给外层重新处理
                        f.seek(-len(nxt), os.SEEK_CUR)
                        break
                    n += 1
                    if len(nxt) < BLK:
                        break
                out.write(struct.pack('<HHII', 0xCAC3, 0, n, 0))
                chunks += 1
            else:
                pending.append(blk)
                pending_blks += 1
                if pending_blks == WINDOW_BLKS:
                    flush_raw()
        flush_raw()

        out.seek(0)
        out.write(struct.pack('<IHHHHIIII', MAGIC, 1, 0, 28, 12, BLK,
                              total_blocks, chunks, 0))

    print('sparse 写出: %s %d bytes, %d chunks, %d blocks'
          % (dst, os.path.getsize(dst), chunks, total_blocks))


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit('用法: python3 img2simg.py <raw> <sparse>')
    main(sys.argv[1], sys.argv[2])
