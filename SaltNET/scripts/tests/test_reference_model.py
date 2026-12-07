"""reference_model.py:答案腳本共用的規格定義。答案都是手算的小例子。

在 SaltNET/scripts 目錄執行:python -m pytest tests
"""
import numpy as np

from reference_model import axis_candidates, decay_lookup, neuron_update, spike_order, unravel_conv_source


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


def test_decay_lookup_zero_identity_table_and_beyond_depth():
    # 表 [60, 56, 53]:Δt 1~3 查表,Δt 4 超過表深度 A = 0,Δt 0 不衰減
    code, same_time = decay_lookup(np.array([0, 1, 2, 3, 4, 100]), np.array([60, 56, 53]))
    assert code[1:].tolist() == [60, 56, 53, 0, 0]
    assert same_time.tolist() == [True, False, False, False, False, False]


def _update(weight, membrane, code, same_time, threshold=None, *, f_a=6, f_v=0, width=12, round_mode="round",
            overflow_mode="wrap"):
    fitted, spike, new_membrane, _ = neuron_update(
        np.array([weight]), np.array([membrane]), np.array([code]), np.array([same_time]),
        None if threshold is None else np.array([threshold]), f_a=f_a, f_V=f_v, membrane_width=width,
        round_mode=round_mode, overflow_mode=overflow_mode)
    return int(fitted[0]), int(spike[0]), int(new_membrane[0])


def test_neuron_update_round_vs_truncate():
    # A*V̂ = 53 * 100 = 5300,f_a = 6:round (5300 + 32) >> 6 = 83,truncate 5300 >> 6 = 82
    assert _update(0, 100, 53, False, round_mode="round")[0] == 83
    assert _update(0, 100, 53, False, round_mode="truncate")[0] == 82


def test_neuron_update_negative_product_rounds_toward_minus_infinity():
    # A*V̂ = 32 * -3 = -96:round (-96 + 32) >> 6 = -1,truncate -96 >> 6 = -2(算術右移往負無限大)
    assert _update(0, -3, 32, False, round_mode="round")[0] == -1
    assert _update(0, -3, 32, False, round_mode="truncate")[0] == -2


def test_neuron_update_same_time_skips_decay():
    # Δt = 0:V̂ 不乘 A,直接 10 + (-3) = 7(A 是什麼都不影響)
    assert _update(-3, 10, 0, True)[0] == 7


def test_neuron_update_weight_shifted_by_f_v():
    # f_V = 2:權重碼 3 加進暫存器是 3 << 2 = 12
    assert _update(3, 5, 0, True, f_v=2)[0] == 17


def test_neuron_update_overflow_wrap_vs_saturate():
    # 4 位元有號暫存器 -8 ~ 7:5 + 4 = 9。wrap 9 - 16 = -7,saturate 夾成 7
    assert _update(4, 5, 0, True, width=4, overflow_mode="wrap")[0] == -7
    assert _update(4, 5, 0, True, width=4, overflow_mode="saturate")[0] == 7
    # 下限:-8 + -1 = -9。wrap 繞到 7,saturate 夾成 -8
    assert _update(-1, -8, 0, True, width=4, overflow_mode="wrap")[0] == 7
    assert _update(-1, -8, 0, True, width=4, overflow_mode="saturate")[0] == -8


def test_neuron_update_threshold_compares_after_overflow_handling():
    # 同上的 5 + 4,門檻 5:wrap 成 -7 不 fire,saturate 成 7 >= 5 fire、歸 0
    assert _update(4, 5, 0, True, 5, width=4, overflow_mode="wrap") == (-7, 0, -7)
    assert _update(4, 5, 0, True, 5, width=4, overflow_mode="saturate") == (7, 1, 0)


def test_neuron_update_threshold_boundary_and_no_threshold():
    # V̂' = 7:門檻 7 剛好 fire,門檻 8 不 fire
    assert _update(0, 7, 0, True, 7) == (7, 1, 0)
    assert _update(0, 7, 0, True, 8) == (7, 0, 7)
    # 不給門檻(不 fire 的層):spike 0,V̂' 直接寫回
    assert _update(0, 7, 0, True, None) == (7, 0, 7)


def test_neuron_update_overflowed_flags_unfitted_value_outside_register():
    # 4 位元有號暫存器 -8 ~ 7:5 + 4 = 9 超出、5 + 2 = 7 沒超出,兩種溢位處理都標
    for overflow_mode in ("wrap", "saturate"):
        overflowed = neuron_update(np.array([4, 2, -1]), np.array([5, 5, -8]), np.zeros(3), np.ones(3, dtype=bool),
                                   None, f_a=6, f_V=0, membrane_width=4, round_mode="round",
                                   overflow_mode=overflow_mode)[3]
        assert overflowed.tolist() == [True, False, True]
