#!/usr/bin/env python3
"""
Convert WeChat XNET v26 models directly to CoreML (.mlpackage via MIL) and optionally ONNX.
Supports PrivacyDetect, OCR (text_det, text_rec, paragraph_det), QBar (QBarDet, QBarSeg, DeepSR).
"""
import os
import sys
import numpy as np
import coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types as mil_types

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from xnet_parser import parse_xnet

DATA_KIND_TO_NP = {
    1: np.float32,
    2: np.int32,
    3: np.int16,
    4: np.int8,
    5: np.uint8,
    6: np.int64,
    9: np.int64,
    10: np.float16,
    11: np.float32,
}

def ro_to_numpy(ro: dict) -> np.ndarray:
    dt = DATA_KIND_TO_NP[ro['data_kind']]
    arr = np.frombuffer(ro['data'], dtype=dt).copy()
    shape = ro['logic_shape']
    if shape:
        arr = arr.reshape(shape)
    else:
        arr = arr.reshape(())
    return arr

def split_points_to_sizes(split_points, dim_size):
    pts = [0] + list(split_points) + [dim_size]
    return [pts[i+1] - pts[i] for i in range(len(pts)-1)]

def topo_sort_ops(model: dict):
    ops = model['ops']
    producer = {}
    for i, op in enumerate(ops):
        for o in op['outputs']:
            producer[o] = i
    visited = [0] * len(ops)
    order = []
    def dfs(u):
        if visited[u] == 2:
            return
        visited[u] = 1
        op = ops[u]
        # Reshape & Resize2D use static output logic_shape directly, so ignore dynamic shape helper inputs
        eff_inputs = op['inputs'][:1] if op['type'] in ('Reshape', 'Resize2D') else op['inputs']
        for inp in eff_inputs:
            p = producer.get(inp)
            if p is not None and visited[p] == 0:
                dfs(p)
        visited[u] = 2
        order.append(op)
    for out_id in model['outputs']:
        p = producer.get(out_id)
        if p is not None:
            dfs(p)
    return order  # only live ops reachable from outputs!


def apply_mil_activation(x, act: dict, prelu_slope=None):
    ak = act['act_kind']
    if ak == 0:
        return x
    elif ak == 2:  # Clip(alpha, beta)
        return mb.clip(x=x, alpha=float(act['alpha']), beta=float(act['beta']))
    elif ak == 3:  # HardSigmoid(alpha, beta): clip(alpha*x + beta, 0, 1)
        ax = mb.mul(x=x, y=np.float32(act['alpha']))
        axb = mb.add(x=ax, y=np.float32(act['beta']))
        return mb.clip(x=axb, alpha=0.0, beta=1.0)
    elif ak == 4:  # HardSwish: x * clip(alpha*x + beta, 0, 1)
        ax = mb.mul(x=x, y=np.float32(act['alpha']))
        axb = mb.add(x=ax, y=np.float32(act['beta']))
        hs = mb.clip(x=axb, alpha=0.0, beta=1.0)
        return mb.mul(x=x, y=hs)
    elif ak == 7:  # LeakyReLU(alpha)
        return mb.leaky_relu(x=x, alpha=float(act['alpha']))
    elif ak == 9:  # PReLU
        assert prelu_slope is not None, "PReLU missing slope tensor"
        return mb.prelu(x=x, alpha=prelu_slope)
    elif ak == 10:  # ReLU
        return mb.relu(x=x)
    elif ak == 13:  # Sigmoid
        return mb.sigmoid(x=x)
    else:
        raise NotImplementedError(f"Unsupported activation kind {ak} ({act})")


def build_coreml(model: dict, out_path: str):
    rw = model['rw']
    ro = model['ro']

    ro_arrays = {}
    for i, t in enumerate(ro):
        arr = ro_to_numpy(t)
        if arr.dtype in (np.float16, np.float64):
            arr = arr.astype(np.float32)
        elif arr.dtype == np.int64:
            arr = arr.astype(np.int32)
        ro_arrays[i] = arr

    in_idx = model['inputs'][0]
    in_name = rw[in_idx]['name'] or 'input'
    in_shape = tuple(rw[in_idx]['logic_shape'])
    live_ops = topo_sort_ops(model)

    @mb.program(input_specs=[mb.TensorSpec(shape=in_shape, dtype=mil_types.fp32)])
    def prog(input):
        env = {in_idx: input}
        ro_cache = {}
        def get_ro(idx):
            if idx not in ro_cache:
                ro_cache[idx] = mb.const(val=ro_arrays[idx])
            return ro_cache[idx]

        for op in live_ops:
            t = op['type']
            p = op['params']
            eff_in_ids = op['inputs'][:1] if t in ('Reshape', 'Resize2D') else op['inputs']
            ins = [env[i] for i in eff_in_ids]
            out_ids = op['outputs']
            w_ids = op['weights']

            if t == 'Conv2D':
                f = p['filter']
                w = get_ro(w_ids[0])
                has_bias = (p['ext1'] != 0) if len(w_ids) >= 2 else False
                b = get_ro(w_ids[1]) if (has_bias and len(w_ids) >= 2) else None
                prelu_w = None
                if p['act']['act_kind'] == 9:
                    prelu_w = get_ro(w_ids[2] if has_bias else w_ids[1])
                pad = np.array([f['pad_t'], f['pad_b'], f['pad_l'], f['pad_r']], dtype=np.int32)
                y = mb.conv(
                    x=ins[0], weight=w, bias=b,
                    strides=np.array([f['stride_h'], f['stride_w']], dtype=np.int32),
                    pad_type='custom', pad=pad,
                    dilations=np.array([f['dilation_h'], f['dilation_w']], dtype=np.int32),
                    groups=p['groups'],
                )
                env[out_ids[0]] = apply_mil_activation(y, p['act'], prelu_slope=prelu_w)

            elif t == 'Conv2DTranspose':
                f = p['filter']
                w_arr = ro_arrays[w_ids[0]]
                # CoreML conv_transpose expects [C_in, C_out/groups, kH, kW]
                in_c = rw[op['inputs'][0]]['logic_shape'][1]
                out_c = rw[out_ids[0]]['logic_shape'][1]
                g = p['groups']
                if w_arr.shape[0] != in_c and w_arr.shape[1] == in_c:
                    w_arr = np.transpose(w_arr, (1, 0, 2, 3)).copy()
                w = mb.const(val=w_arr)
                b = get_ro(w_ids[1]) if len(w_ids) > 1 else None
                pad = np.array([f['pad_t'], f['pad_b'], f['pad_l'], f['pad_r']], dtype=np.int32)
                out_sh = rw[out_ids[0]]['logic_shape']
                y = mb.conv_transpose(
                    x=ins[0], weight=w, bias=b,
                    strides=np.array([f['stride_h'], f['stride_w']], dtype=np.int32),
                    pad_type='custom', pad=pad,
                    output_shape=np.array(out_sh, dtype=np.int32),
                    dilations=np.array([f['dilation_h'], f['dilation_w']], dtype=np.int32),
                    groups=g,
                )
                env[out_ids[0]] = apply_mil_activation(y, p['act'])

            elif t == 'Activation':
                prelu_w = get_ro(w_ids[0]) if (p['act_kind'] == 9 and w_ids) else None
                env[out_ids[0]] = apply_mil_activation(ins[0], p, prelu_slope=prelu_w)

            elif t == 'ElementWise':
                ek = p['elt_kind']
                y = ins[0]
                for other in ins[1:]:
                    if ek == 1:
                        y = mb.mul(x=y, y=other)
                    elif ek == 2:
                        y = mb.add(x=y, y=other)
                    else:
                        raise NotImplementedError(f"MIL ElementWise kind {ek}")
                env[out_ids[0]] = apply_mil_activation(y, p['act'])

            elif t == 'Binary':
                bk = p['bin_kind']
                x = ins[0]
                y = ins[1] if len(ins) > 1 else get_ro(w_ids[0])
                # Cast int/float mismatch if needed
                if bk == 0:
                    res = mb.add(x=x, y=y)
                elif bk == 1:
                    res = mb.sub(x=x, y=y)
                elif bk == 2:
                    res = mb.mul(x=x, y=y)
                elif bk == 3:
                    res = mb.real_div(x=x, y=y)
                elif bk == 15:  # Greater
                    res = mb.greater(x=x, y=y)
                else:
                    raise NotImplementedError(f"MIL Binary kind {bk}")
                env[out_ids[0]] = res

            elif t == 'Pooling2D':
                f = p['filter']
                pad = np.array([f['pad_t'], f['pad_b'], f['pad_l'], f['pad_r']], dtype=np.int32)
                if p['pool_kind'] == 1:
                    y = mb.max_pool(
                        x=ins[0],
                        kernel_sizes=np.array([f['kernel_h'], f['kernel_w']], dtype=np.int32),
                        strides=np.array([f['stride_h'], f['stride_w']], dtype=np.int32),
                        pad_type='custom', pad=pad,
                        ceil_mode=bool(p['ceil_mode']),
                    )
                elif p['pool_kind'] == 0:
                    y = mb.avg_pool(
                        x=ins[0],
                        kernel_sizes=np.array([f['kernel_h'], f['kernel_w']], dtype=np.int32),
                        strides=np.array([f['stride_h'], f['stride_w']], dtype=np.int32),
                        pad_type='custom', pad=pad,
                        ceil_mode=bool(p['ceil_mode']),
                        exclude_padding_from_average=not bool(p['count_include_pad']),
                    )
                else:
                    raise NotImplementedError(f"MIL Pooling2D kind {p['pool_kind']}")
                env[out_ids[0]] = apply_mil_activation(y, p['act'])

            elif t == 'GlobalPooling':
                if p['pool_kind'] == 0:
                    y = mb.reduce_mean(x=ins[0], axes=np.array([2, 3], dtype=np.int32), keep_dims=True)
                elif p['pool_kind'] == 1:
                    y = mb.reduce_max(x=ins[0], axes=np.array([2, 3], dtype=np.int32), keep_dims=True)
                else:
                    raise NotImplementedError(f"MIL GlobalPooling kind {p['pool_kind']}")
                env[out_ids[0]] = apply_mil_activation(y, p['act'])

            elif t == 'Concat':
                env[out_ids[0]] = mb.concat(values=ins, axis=p['axis'], interleave=False)

            elif t == 'Split':
                axis = p['axis']
                in_sh = rw[op['inputs'][0]]['logic_shape']
                sizes = split_points_to_sizes(p['split_points'], in_sh[axis])
                res = mb.split(x=ins[0], split_sizes=np.array(sizes, dtype=np.int32), axis=axis)
                for oi, rvar in zip(out_ids, res):
                    env[oi] = rvar

            elif t == 'Reshape':
                # Use static logic_shape of output directly (cleanest for ANE & avoids int64 shape subgraphs!)
                out_sh = rw[out_ids[0]]['logic_shape']
                env[out_ids[0]] = mb.reshape(x=ins[0], shape=np.array(out_sh, dtype=np.int32))

            elif t == 'Permute':
                env[out_ids[0]] = mb.transpose(x=ins[0], perm=np.array(p['orders'], dtype=np.int32))

            elif t == 'MatMul':
                if len(ins) > 1:
                    y = mb.matmul(x=ins[0], y=ins[1])
                else:
                    w_arr = ro_arrays[w_ids[0]]
                    x_last = rw[op['inputs'][0]]['logic_shape'][-1]
                    tb = (w_arr.ndim == 2 and w_arr.shape[0] != x_last and w_arr.shape[1] == x_last)
                    w = get_ro(w_ids[0])
                    y = mb.matmul(x=ins[0], y=w, transpose_y=tb)
                    if len(w_ids) > 1:
                        y = mb.add(x=y, y=get_ro(w_ids[1]))
                env[out_ids[0]] = apply_mil_activation(y, p['act'])

            elif t == 'FullyConnected':
                w = get_ro(w_ids[0])
                y = mb.matmul(x=ins[0], y=w)
                if len(w_ids) > 1:
                    y = mb.add(x=y, y=get_ro(w_ids[1]))
                env[out_ids[0]] = apply_mil_activation(y, p['act'])

            elif t == 'Softmax':
                env[out_ids[0]] = mb.softmax(x=ins[0], axis=p['axis'])

            elif t == 'Resize2D':
                in_sh = rw[op['inputs'][0]]['logic_shape']
                out_sh = rw[out_ids[0]]['logic_shape']
                mode = p['i'][0]
                if mode == 0:  # nearest
                    if out_sh[2] % in_sh[2] == 0 and out_sh[3] % in_sh[3] == 0:
                        env[out_ids[0]] = mb.upsample_nearest_neighbor(
                            x=ins[0],
                            scale_factor_height=out_sh[2] // in_sh[2],
                            scale_factor_width=out_sh[3] // in_sh[3],
                        )
                    else:
                        env[out_ids[0]] = mb.resize_nearest_neighbor(
                            x=ins[0],
                            target_size_height=out_sh[2],
                            target_size_width=out_sh[3],
                        )
                else:  # linear / bilinear
                    env[out_ids[0]] = mb.resize_bilinear(
                        x=ins[0],
                        target_size_height=out_sh[2],
                        target_size_width=out_sh[3],
                        sampling_mode='DEFAULT',
                    )

            elif t == 'Slice':
                in_sh = rw[op['inputs'][0]]['logic_shape']
                ndim = len(in_sh)
                begin = [0] * ndim
                end = list(in_sh)
                stride = [1] * ndim
                steps_arr = p['steps'] if p['steps'] else [1] * len(p['starts'])
                for st, en, ax, sp in zip(p['starts'], p['ends'], p['axes'], steps_arr):
                    if ax < 0: ax += ndim
                    begin[ax] = st
                    end[ax] = min(en, in_sh[ax]) if en > 0 else en
                    stride[ax] = sp
                env[out_ids[0]] = mb.slice_by_index(
                    x=ins[0],
                    begin=np.array(begin, dtype=np.int32),
                    end=np.array(end, dtype=np.int32),
                    stride=np.array(stride, dtype=np.int32),
                )

            elif t == 'DepthToSpace':
                env[out_ids[0]] = mb.pixel_shuffle(x=ins[0], upscale_factor=p['block_size'])

            elif t == 'ShuffleChannel':
                g = p['groups']
                n, c, h, w = rw[op['inputs'][0]]['logic_shape']
                y = mb.reshape(x=ins[0], shape=np.array([n, g, c // g, h, w], dtype=np.int32))
                y = mb.transpose(x=y, perm=np.array([0, 2, 1, 3, 4], dtype=np.int32))
                env[out_ids[0]] = mb.reshape(x=y, shape=np.array([n, c, h, w], dtype=np.int32))

            elif t == 'Squeeze':
                env[out_ids[0]] = mb.squeeze(x=ins[0], axes=np.array(p['axes'], dtype=np.int32))

            elif t == 'Unsqueeze':
                env[out_ids[0]] = mb.expand_dims(x=ins[0], axes=np.array(p['axes'], dtype=np.int32))

            elif t == 'Reduce':
                rk = p['reduce_kind']
                axes = np.array(p['axes'], dtype=np.int32)
                kd = bool(p['keep_dims'])
                if rk == 5:  # ReduceMean
                    env[out_ids[0]] = mb.reduce_mean(x=ins[0], axes=axes, keep_dims=kd)
                else:
                    raise NotImplementedError(f"MIL Reduce kind {rk}")

            elif t == 'Shape':
                env[out_ids[0]] = mb.const(val=np.array(rw[op['inputs'][0]]['logic_shape'], dtype=np.int32))

            elif t == 'Gather':
                if len(ins) == 1 and w_ids and ro_arrays[w_ids[0]].ndim <= 1:
                    idx_arr = ro_arrays[w_ids[0]]
                    in_sh = rw[op['inputs'][0]]['logic_shape']
                    ndim = len(in_sh)
                    ax = p['axis'] if p['axis'] >= 0 else p['axis'] + ndim
                    def slice_one(iv):
                        if iv < 0: iv += in_sh[ax]
                        begin = [0] * ndim
                        end = list(in_sh)
                        begin[ax] = int(iv)
                        end[ax] = int(iv) + 1
                        return mb.slice_by_index(
                            x=ins[0],
                            begin=np.array(begin, dtype=np.int32),
                            end=np.array(end, dtype=np.int32),
                            stride=np.array([1] * ndim, dtype=np.int32),
                        )
                    if idx_arr.ndim == 0:
                        sl = slice_one(int(idx_arr.item()))
                        env[out_ids[0]] = mb.squeeze(x=sl, axes=np.array([ax], dtype=np.int32))
                    else:
                        parts = [slice_one(int(v)) for v in idx_arr.tolist()]
                        env[out_ids[0]] = mb.concat(values=parts, axis=ax, interleave=False)
                else:
                    idx = ins[1] if len(ins) > 1 else get_ro(w_ids[0])
                    env[out_ids[0]] = mb.gather(x=ins[0], indices=idx, axis=p['axis'])

            elif t == 'Cast':
                dk = p['to_kind']
                if dk == 1 or dk == 10:
                    env[out_ids[0]] = mb.cast(x=ins[0], dtype='fp32')
                elif dk in (2, 6, 9):
                    env[out_ids[0]] = mb.cast(x=ins[0], dtype='int32')
                else:
                    env[out_ids[0]] = mb.cast(x=ins[0], dtype='fp32')

            elif t == 'Const':
                env[out_ids[0]] = get_ro(w_ids[0])

            else:
                raise NotImplementedError(f"MIL unhandled op {t} ({op['name']})")

        outs = []
        for idx in model['outputs']:
            v = env[idx]
            if mil_types.is_bool(v.dtype) or v.dtype == mil_types.bool or (
                hasattr(v.dtype, 'get_primitive') and v.dtype.get_primitive() == mil_types.bool
            ):
                v = mb.cast(x=v, dtype='fp32')
            outs.append(mb.identity(x=v, name=(rw[idx]['name'] or f'out_{idx}').replace('/', '_')))
        return tuple(outs) if len(outs) > 1 else outs[0]

    # RepVGG reparameterized models (e.g. text_det) have fused BN weights up to ~3000,
    # which overflow FP16 intermediate activations (>65504 -> NaN). Automatically use FP32 compute for those.
    max_w = max(
        (float(np.max(np.abs(a))) for a in ro_arrays.values() if a.size > 0 and np.issubdtype(a.dtype, np.floating)),
        default=0.0,
    )
    precision = ct.precision.FLOAT32 if max_w > 50.0 else ct.precision.FLOAT16
    mlmodel = ct.convert(
        prog,
        convert_to='mlprogram',
        compute_precision=precision,
        minimum_deployment_target=ct.target.macOS14,
    )
    mlmodel.save(out_path)
    return mlmodel


if __name__ == '__main__':
    import traceback
    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)
    xnet_files = sys.argv[2:]
    for xp in xnet_files:
        base = os.path.splitext(os.path.basename(xp))[0]
        mlpkg = os.path.join(out_dir, base + '.mlpackage')
        try:
            m = parse_xnet(xp)
            build_coreml(m, mlpkg)
            print(f"OK_COREML {base}.mlpackage")
        except Exception as e:
            print(f"FAIL_COREML {base}: {e}")
            traceback.print_exc()
