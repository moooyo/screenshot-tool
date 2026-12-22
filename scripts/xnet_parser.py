#!/usr/bin/env python3
"""
XNET v26 binary model parser — reverse-engineered directly from WeChat 4.2.1 libwxocr.dylib.
"""
import struct
import sys
import os
import glob

class Reader:
    def __init__(self, data: bytes):
        self.data = data
        self.pos = 0

    def remaining(self):
        return len(self.data) - self.pos

    def read_bytes(self, n: int) -> bytes:
        if self.pos + n > len(self.data):
            raise EOFError(f"EOF at {self.pos:#x}, needed {n}, len={len(self.data):#x}")
        b = self.data[self.pos:self.pos + n]
        self.pos += n
        return b

    def i8(self):  return struct.unpack('<b', self.read_bytes(1))[0]
    def u8(self):  return struct.unpack('<B', self.read_bytes(1))[0]
    def i16(self): return struct.unpack('<h', self.read_bytes(2))[0]
    def u16(self): return struct.unpack('<H', self.read_bytes(2))[0]
    def i32(self): return struct.unpack('<i', self.read_bytes(4))[0]
    def u32(self): return struct.unpack('<I', self.read_bytes(4))[0]
    def f32(self): return struct.unpack('<f', self.read_bytes(4))[0]
    def f64(self): return struct.unpack('<d', self.read_bytes(8))[0]

    def string(self) -> str:
        n = self.u32()
        return self.read_bytes(n).decode('utf-8', errors='replace')

    def i32_vec(self):
        n = self.u32()
        if n == 0:
            return []
        return list(struct.unpack(f'<{n}i', self.read_bytes(n * 4)))

    def f32_vec(self):
        n = self.u32()
        if n == 0:
            return []
        return list(struct.unpack(f'<{n}f', self.read_bytes(n * 4)))

    def physc_layout(self):
        return (self.i32(), self.i32(), self.i32())

    def physc_layout_vec(self):
        n = self.u32()
        return [self.physc_layout() for _ in range(n)]

    def mem_block(self) -> bytes:
        n = self.u32()
        return self.read_bytes(n)


def read_activation_params(r: Reader):
    return {
        'act_kind': r.i32(),
        'alpha': r.f32(),
        'beta': r.f32(),
    }


def read_filter2d_params(r: Reader):
    # From 0x61c010 (10 x int32):
    # Note: the first int32 (kernelH) is read by caller 0x61be88 before calling 0x61c010!
    # Wait: let's keep all 11 ints together in read_conv2d_params.
    return {
        'kernel_w': r.i32(),
        'pad_mode': r.i32(),
        'pad_t': r.i32(),
        'pad_b': r.i32(),
        'pad_l': r.i32(),
        'pad_r': r.i32(),
        'stride_h': r.i32(),
        'stride_w': r.i32(),
        'dilation_h': r.i32(),
        'dilation_w': r.i32(),
    }


def read_conv2d_params(r: Reader):
    act = read_activation_params(r)
    kernel_h = r.i32()
    f2d = read_filter2d_params(r)
    f2d['kernel_h'] = kernel_h
    in_c = r.i32()
    out_c = r.i32()
    groups = r.i32()
    ext1 = r.i16()
    ext2 = r.i16()
    return {
        'act': act,
        'filter': f2d,
        'in_c': in_c,
        'out_c': out_c,
        'groups': groups,
        'ext1': ext1,
        'ext2': ext2,
    }


def read_pooling2d_params(r: Reader):
    act = read_activation_params(r)
    kernel_h = r.i32()
    f2d = read_filter2d_params(r)
    f2d['kernel_h'] = kernel_h
    pool_kind = r.i32()
    ceil_mode = r.i32()
    count_include_pad = r.i32()
    return {
        'act': act,
        'filter': f2d,
        'pool_kind': pool_kind,
        'ceil_mode': ceil_mode,
        'count_include_pad': count_include_pad,
    }


def read_op_params(r: Reader, kind: int):
    if kind == 0x00:  # Activation
        return ('Activation', read_activation_params(r))
    elif kind == 0x01:  # ArgMaxMin
        return ('ArgMaxMin', {'b0': r.u8(), 'b1': r.u8(), 'b2': r.u8(), 'axis': r.i32()})
    elif kind == 0x02:  # BatchNorm (0x61b2dc: 4x4B + 4x1B)
        return ('BatchNorm', {
            'f0': r.f32(), 'f1': r.f32(), 'i2': r.i32(), 'i3': r.i32(),
            'b0': r.u8(), 'b1': r.u8(), 'b2': r.u8(), 'b3': r.u8(),
        })
    elif kind == 0x03:  # Bias
        return ('Bias', {'axis': r.i32(), 'i1': r.i32()})
    elif kind == 0x04:  # Binary
        return ('Binary', {'bin_kind': r.i32()})
    elif kind == 0x05:  # Cast
        return ('Cast', {'to_kind': r.i32()})
    elif kind == 0x06:  # Concat
        return ('Concat', {'axis': r.i32()})
    elif kind == 0x07:  # Const
        return ('Const', {'i0': r.i32()})
    elif kind == 0x08:  # ConstOfShape
        return ('ConstOfShape', {'data_kind': r.i32(), 'i1': r.i32(), 'val': r.f64()})
    elif kind == 0x0b:  # Conv2D
        return ('Conv2D', read_conv2d_params(r))
    elif kind == 0x0c:  # Conv2DTranspose
        return ('Conv2DTranspose', read_conv2d_params(r))
    elif kind == 0x12:  # ElementWise (act + int32 elt_kind + f32_vec coeffs)
        return ('ElementWise', {'act': read_activation_params(r), 'elt_kind': r.i32(), 'coeffs': r.f32_vec()})
    elif kind == 0x13:  # Expand (no params)
        return ('Expand', {})
    elif kind == 0x14:  # FakeQuantize (4 x 4B)
        return ('FakeQuantize', {'i0': r.i32(), 'i1': r.i32(), 'f2': r.f32(), 'f3': r.f32()})
    elif kind == 0x15:  # Flatten
        return ('Flatten', {'axis': r.i32(), 'end_axis': r.i32()})
    elif kind == 0x16:  # FullyConnected
        return ('FullyConnected', {'act': read_activation_params(r), 'i0': r.i32(), 'i1': r.i32(), 'i2': r.i32(), 'i3': r.i32()})
    elif kind == 0x17:  # Gather
        return ('Gather', {'axis': r.i32(), 'i1': r.i32()})
    elif kind == 0x18:  # GatherND
        return ('GatherND', {'i0': r.i32(), 'i1': r.i32()})
    elif kind == 0x19:  # Gemm
        return ('Gemm', {'alpha': r.f32(), 'beta': r.f32(), 's0': r.i16(), 's1': r.i16(), 's2': r.i16(), 's3': r.i16(), 's4': r.i16()})
    elif kind == 0x1a:  # GlobalPooling
        return ('GlobalPooling', {'act': read_activation_params(r), 'pool_kind': r.i32()})
    elif kind == 0x1b:  # GroupNorm
        return ('GroupNorm', {'i0': r.i32(), 'f1': r.f32(), 'i2': r.i32()})
    elif kind == 0x1d:  # InstanceNorm
        return ('InstanceNorm', {'i0': r.i32(), 'f1': r.f32()})
    elif kind == 0x1e:  # LayerNorm
        return ('LayerNorm', {'i0': r.i32(), 'f1': r.f32(), 'i2': r.i32()})
    elif kind == 0x1f:  # LpNorm
        return ('LpNorm', {'i0': r.i32(), 'i1': r.i32()})
    elif kind == 0x21:  # Lstm
        return ('Lstm', {
            'acts': [read_activation_params(r) for _ in range(6)],
            'f0': r.f32(),
            'b': [r.u8() for _ in range(10)],
            'hidden_size': r.i32(),
            'i1': r.i32(),
        })
    elif kind == 0x22:  # MatMul
        return ('MatMul', {'act': read_activation_params(r), 's0': r.i16(), 's1': r.i16(), 's2': r.i16(), 's3': r.i16()})
    elif kind == 0x23:  # Normalize
        return ('Normalize', {'i0': r.i32(), 'i1': r.i32(), 'f2': r.f32()})
    elif kind == 0x24:  # Pad (0x61ee98: i32 + u8 + u8 + padsB + padsE + f32 + i32 + f64)
        return ('Pad', {
            'mode': r.i32(), 'b0': r.u8(), 'b1': r.u8(),
            'pads_b': r.i32_vec(), 'pads_e': r.i32_vec(),
            'f0': r.f32(), 'i1': r.i32(), 'd2': r.f64(),
        })
    elif kind == 0x25:  # Permute
        return ('Permute', {'orders': r.i32_vec()})
    elif kind == 0x27:  # Pooling2D
        return ('Pooling2D', read_pooling2d_params(r))
    elif kind == 0x29:  # Range (no params?)
        return ('Range', {})
    elif kind == 0x2a:  # Reduce
        return ('Reduce', {'reduce_kind': r.i32(), 'keep_dims': r.i16(), 'noop': r.i16(), 'axes': r.i32_vec()})
    elif kind == 0x2b:  # ReLayout
        return ('ReLayout', {'i0': r.i32(), 'i1': r.i32()})
    elif kind == 0x2c:  # Reshape
        return ('Reshape', {'s0': r.i16(), 's1': r.i16(), 'shape': r.i32_vec()})
    elif kind == 0x2d:  # Resize2D (7 x 4B: check raw ints & floats)
        raw = [r.read_bytes(4) for _ in range(7)]
        return ('Resize2D', {
            'i': [struct.unpack('<i', b)[0] for b in raw],
            'f': [struct.unpack('<f', b)[0] for b in raw],
        })
    elif kind == 0x2f:  # Scale
        return ('Scale', {'axis': r.i32(), 'i1': r.i32()})
    elif kind == 0x31:  # Shape
        return ('Shape', {'i0': r.i32()})
    elif kind == 0x32:  # ShuffleChannel
        return ('ShuffleChannel', {'groups': r.i32()})
    elif kind == 0x33:  # Split
        return ('Split', {'axis': r.i32(), 'split_points': r.i32_vec()})
    elif kind == 0x34:  # Slice
        return ('Slice', {
            'b': [r.u8(), r.u8(), r.u8(), r.u8()],
            'starts': r.i32_vec(), 'ends': r.i32_vec(), 'axes': r.i32_vec(), 'steps': r.i32_vec(),
        })
    elif kind == 0x35:  # Softmax
        return ('Softmax', {'axis': r.i32(), 'i1': r.i32(), 'i2': r.i32()})
    elif kind == 0x36:  # Squeeze
        return ('Squeeze', {'axes': r.i32_vec()})
    elif kind == 0x37:  # Tile (no params)
        return ('Tile', {})
    elif kind == 0x38:  # Unary
        return ('Unary', {'unary_kind': r.i32()})
    elif kind == 0x39:  # Unsqueeze
        return ('Unsqueeze', {'axes': r.i32_vec()})
    elif kind == 0x3a:  # Where (no params)
        return ('Where', {})
    elif kind == 0x3c:  # DepthToSpace
        return ('DepthToSpace', {'block_size': r.i32(), 'mode': r.i32()})
    elif kind == 0x3d:  # SpaceToDepth
        return ('SpaceToDepth', {'block_size': r.i32(), 'mode': r.i32()})
    elif kind == 0x45:  # Conv2DTranspose2
        return ('Conv2DTranspose2', read_conv2d_params(r))
    else:
        raise NotImplementedError(f"Unhandled op kind {kind:#x} ({kind}) at pos {r.pos:#x}")


def read_tensor_params(r: Reader):
    data_kind = r.i32()
    logic_layout = r.i32()
    # DnnQuantParams (0x621cfc):
    q_mode = r.i32()
    q_axis = r.i32()
    q_s0 = r.i16()
    q_s1 = r.i16()
    q_i2 = r.i32()
    scales = r.mem_block()
    zero_points = r.mem_block()
    logic_shape = r.i32_vec()
    return {
        'data_kind': data_kind,
        'logic_layout': logic_layout,
        'quant': (q_mode, q_axis, q_s0, q_s1, q_i2, len(scales), len(zero_points)),
        'scales': scales,
        'zero_points': zero_points,
        'logic_shape': logic_shape,
    }


def parse_xnet(path: str):
    with open(path, 'rb') as f:
        data = f.read()
    r = Reader(data)
    magic = r.read_bytes(4)
    assert magic == b'XNET', f"Bad magic: {magic}"
    version = r.i32()
    assert version == 26, f"Unexpected version: {version}"
    meta = r.string()
    num_ops = r.u32()
    ops = []
    for i in range(num_ops):
        op_start = r.pos
        name = r.string()
        kind = r.i32()
        weights = r.i32_vec()
        inputs = r.i32_vec()
        outputs = r.i32_vec()
        in_layouts = r.physc_layout_vec()
        out_layouts = r.physc_layout_vec()
        pref_layout = r.physc_layout()
        flags = r.i32()
        try:
            op_type, params = read_op_params(r, kind)
        except NotImplementedError as e:
            print(f"[{os.path.basename(path)}] op {i}/{num_ops} name={name!r} kind={kind:#x} at {op_start:#x}: {e}")
            return None
        ops.append({
            'index': i,
            'name': name,
            'kind': kind,
            'type': op_type,
            'weights': weights,
            'inputs': inputs,
            'outputs': outputs,
            'in_layouts': in_layouts,
            'out_layouts': out_layouts,
            'pref_layout': pref_layout,
            'flags': flags,
            'params': params,
        })

    model_inputs = r.i32_vec()
    model_outputs = r.i32_vec()
    model_in_layouts = r.physc_layout_vec()
    model_out_layouts = r.physc_layout_vec()

    num_rw = r.u32()
    rw_operands = []
    for _ in range(num_rw):
        name = r.string()
        tp = read_tensor_params(r)
        tp['name'] = name
        rw_operands.append(tp)

    num_ro = r.u32()
    ro_operands = []
    for _ in range(num_ro):
        name = r.string()
        tp = read_tensor_params(r)
        tp['name'] = name
        tp['data'] = r.mem_block()
        ro_operands.append(tp)

    return {
        'path': path,
        'version': version,
        'meta': meta,
        'ops': ops,
        'inputs': model_inputs,
        'outputs': model_outputs,
        'rw': rw_operands,
        'ro': ro_operands,
        'trailing_bytes': r.remaining(),
    }


if __name__ == '__main__':
    paths = sys.argv[1:] or sorted(glob.glob('/Volumes/My Shared Files/workspace/wechat_res/*.xnet'))
    for p in paths:
        try:
            m = parse_xnet(p)
            if m:
                types = {}
                for op in m['ops']:
                    types[op['type']] = types.get(op['type'], 0) + 1
                print(f"OK {os.path.basename(p)}: ops={len(m['ops'])} rw={len(m['rw'])} ro={len(m['ro'])} trailing={m['trailing_bytes']} types={types}")
        except Exception as e:
            print(f"ERR {os.path.basename(p)}: {e}")
