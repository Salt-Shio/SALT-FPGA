"""export_mem.py 的 conv_layer_lines、fc_layer_lines:一層的三種檔放什麼、整層一個門檻、不 fire 的層。

答案都是手算的小例子。export 本身要讀量化模型檔、需要 salt,不在這裡測,用實際的量化模型檔跑過確認。
在 SaltNET/scripts 目錄執行:python -m pytest tests
"""
import numpy as np
import pytest

from export_mem import conv_layer_lines, fc_layer_lines

DECAY_TABLE = np.array([60, 56, 53])   # f_a = 6 -> 3c, 38, 35


def _conv(**changes):
    # OC=2、C=1、K=2、權重 4 位元:o_c 0 = 3, -1, 0, -7 -> 90f3,o_c 1 = 5, 6, 7, -8 -> 8765
    arguments = dict(weight_codes=np.array([[3, -1, 0, -7], [5, 6, 7, -8]]), in_channels=1, kernel_size=2,
                     weight_bits=4, v_th=np.array([24, 35]), register_bits=9, shared_threshold=False,
                     decay_table=DECAY_TABLE, f_a=6)
    return conv_layer_lines(**{**arguments, **changes})


def test_conv_three_files():
    # 門檻 9 位元:24 = 018,35 = 023
    assert _conv() == {"weight": ["90f3", "8765"], "threshold": ["018", "023"], "decay": ["3c", "38", "35"]}


def test_conv_shared_threshold_is_one_line():
    assert _conv(v_th=np.array([24, 24]), shared_threshold=True)["threshold"] == ["018"]


def test_conv_without_threshold_raises():
    with pytest.raises(ValueError, match="fire"):
        _conv(v_th=None)


def test_conv_threshold_out_of_register_raises():
    # 9 位元二補數上限 255
    with pytest.raises(ValueError):
        _conv(v_th=np.array([24, 256]))


def _fc(**changes):
    # n_out=3、n_in=1、n_col=2、權重 8 位元:5, -1, -2 -> 第 0 列 ff05,第 1 列(第 1 行補 0)00fe
    arguments = dict(weight_codes=np.array([[5], [-1], [-2]]), weight_bits=8, v_th=None, register_bits=11,
                     shared_threshold=False, decay_table=DECAY_TABLE, f_a=6, n_col=2)
    return fc_layer_lines(**{**arguments, **changes})


def test_fc_without_threshold_when_not_firing():
    assert _fc() == {"weight": ["ff05", "00fe"], "decay": ["3c", "38", "35"]}


def test_fc_threshold_packed_per_row():
    # 門檻 11 位元、n_col=2 -> 寬字 22 位元、6 個字元
    # 第 0 列:24 | 35 << 11 = 0x18 | 0x11800 = 0x11818,第 1 列:63 = 0x3f,第 1 行補 0
    contents = _fc(v_th=np.array([24, 35, 63]))
    assert contents["threshold"] == ["011818", "00003f"]
    assert list(contents) == ["weight", "threshold", "decay"]


def test_fc_shared_threshold_is_one_line():
    # 整層一個門檻 300,11 位元 -> 12c,不照 n_col 接成寬字
    assert _fc(v_th=np.array([300, 300, 300]), shared_threshold=True)["threshold"] == ["12c"]


def test_fc_n_col_less_than_one_raises():
    with pytest.raises(ValueError):
        _fc(n_col=0)
