"""reference_model.py:答案腳本共用的規格定義。答案都是手算的小例子。

在 SaltNET/scripts 目錄執行:python -m pytest tests
"""
import numpy as np

from reference_model import axis_candidates, spike_order, unravel_conv_source


def _valid_pairs(coord, kernel_size, stride, padding, out_size):
    """一個座標的合法候選 [(o, tap), ...]。"""
    candidate_count = (kernel_size - 1) // stride + 1
    out, valid, tap = axis_candidates(np.array([coord]), kernel_size, stride, padding, candidate_count, out_size)
    return [(int(o), int(t)) for o, v, t in zip(out[0], valid[0], tap[0]) if v]


def test_axis_candidates_padding_cuts_the_left_candidate():
    # K=3、S=1、P=1:輸出 o 看輸入 o-1 ~ o+1。輸入 0 在輸出 0 的 tap 1、輸出 1 的 tap 0,
    # 輸出 -1 不存在
    assert _valid_pairs(0, 3, 1, 1, 4) == [(0, 1), (1, 0)]


def test_axis_candidates_interior_coordinate_has_all_candidates():
    # K=3、S=1、P=1:輸入 2 在輸出 1、2、3 的 tap 2、1、0
    assert _valid_pairs(2, 3, 1, 1, 4) == [(1, 2), (2, 1), (3, 0)]


def test_axis_candidates_stride_two_with_overlap():
    # K=3、S=2、P=1,輸出 o 看輸入 2o-1 ~ 2o+1。輸入 1 在輸出 0 的 tap 2、輸出 1 的 tap 0
    assert _valid_pairs(1, 3, 2, 1, 3) == [(0, 2), (1, 0)]


def test_axis_candidates_cut_by_output_size():
    # 同上,輸入 4 在輸出 2 的 tap 1,輸出 3 超出 out_size 3
    assert _valid_pairs(4, 3, 2, 1, 3) == [(2, 1)]


def test_axis_candidates_stride_larger_than_kernel_has_gaps():
    # K=1、S=2、P=0:每個輸出只看輸入 2o。輸入 1 沒有候選,輸入 2 在輸出 1 的 tap 0
    assert _valid_pairs(1, 1, 2, 0, 4) == []
    assert _valid_pairs(2, 1, 2, 0, 4) == [(1, 0)]


def test_axis_candidates_shape_is_events_by_candidate_count():
    out, valid, tap = axis_candidates(np.arange(7), 5, 2, 2, 3, 4)
    assert out.shape == valid.shape == tap.shape == (7, 3)


def test_unravel_conv_source_row_major():
    # C=2、H=3、W=4:編號 = c*12 + y*4 + x。23 = 1*12 + 2*4 + 3
    x, y, c = unravel_conv_source(np.array([0, 23, 5]), 3, 4)
    assert (x.tolist(), y.tolist(), c.tolist()) == ([0, 3, 1], [0, 2, 1], [0, 1, 0])


def test_unravel_conv_source_keeps_shape():
    x, y, c = unravel_conv_source(np.zeros((2, 3), dtype=np.int64), 3, 4)
    assert x.shape == y.shape == c.shape == (2, 3)


def test_spike_order_ascending_neuron_index():
    # 第 3 筆事件讓 12、5 fire,送出順序 5、12
    assert spike_order([12, 5]) == [5, 12]
    assert spike_order([]) == []
