#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 ext4 原始镜像转成 Android sparse（fastboot 刷 userdata 需要 sparse）。

用法: python3 img2simg.py <raw ext4> <out sparse>

流式实现：只在内存里保留一个 1MB 窗口，2GB 镜像也不会吃爆内存
（红米 2 只有 1~2GB RAM，在手机上跑也不会 OOM）。
全零块写成 don't-care chunk，典型 rootfs 能压到原始的 1/5 左右。
"""
import os
import struct
import sys

BLK = 4096
WINDOW_BLKS = 256          # 1MB 原始数据一个 raw chunk
MAGIC = 0xED26FF3A
ZERO = bytes(BLK)
CHUNK_HDR = 12             # chunk 头长度，total_sz 必须把它算进去

# 字段语义（AOSP libsparse，已被 fastboot/simg2img 实测钉死）：
#   chunk_header = {chunk_type u16, reserved u16, chunk_sz u32, total_sz u32}
#   total_sz 是「整个 chunk 的字节数」，**包含 12 字节头本身**。
#     RAW (0xCAC1):        total_sz = 12 + chunk_sz * blk_size
#     DONT_CARE (0xCAC3):  total_sz = 12            （没有数据体）
#     FILL (0xCAC2):       total_sz = 12 + 4
#     CRC32 (0xCAC4):      total_sz = 12 + 4
# 写成 chunk_sz*blk_size（漏掉头）或给 DONT_CARE 写 0/块字节数，都会让
# fastboot 直接报 "Invalid sparse file format at data block" /
# "don't care size ... is not a multiple of the block size" 而拒刷。


def main(src, dst):
    size = os.path.getsize(src)
    total_blocks = (size + BLK - 1) // BLK

    def read_block(f):
        b = f.read(BLK)
        if len(b) < BLK:
            b += bytes(BLK - len(b))
        return b

    with open(src, 'rb') as f, open(dst, 'wb') as out:
        out.write(b'\0' * 28)          # 头部占位，最后回填
        chunks = 0
        raw_buf = []
        raw_blks = 0

        def flush_raw():
            nonlocal chunks, raw_buf, raw_blks
            if not raw_buf:
                return
            payload = b''.join(raw_buf)
            out.write(struct.pack('<HHII', 0xCAC1, 0, raw_blks,
                                  CHUNK_HDR + len(payload)))
            out.write(payload)
            chunks += 1
            raw_buf = []
            raw_blks = 0

        i = 0
        while i < total_blocks:
            blk = read_block(f)
            if blk != ZERO:
                raw_buf.append(blk)
                raw_blks += 1
                if raw_blks == WINDOW_BLKS:
                    flush_raw()
                i += 1
                continue

            # 零块：向前合并所有连续零块，注意一次迭代会消耗多块，
            # 所以必须用块索引推进（用迭代次数计数会多写块，fastboot 会拒绝）
            flush_raw()
            j = i + 1
            while j < total_blocks:
                nxt = read_block(f)
                if nxt != ZERO:
                    f.seek(-BLK, os.SEEK_CUR)   # 退回，留给外层处理
                    break
                j += 1
            out.write(struct.pack('<HHII', 0xCAC3, 0, j - i, CHUNK_HDR))
            chunks += 1
            i = j

        flush_raw()

        assert i == total_blocks
        out.seek(0)
        out.write(struct.pack('<IHHHHIIII', MAGIC, 1, 0, 28, 12, BLK,
                              total_blocks, chunks, 0))

    print('sparse 写出: %s %d bytes, %d chunks, %d blocks'
          % (dst, os.path.getsize(dst), chunks, total_blocks))


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit('用法: python3 img2simg.py <raw> <sparse>')
    main(sys.argv[1], sys.argv[2])
