"""fpga_export.py:hex 行格式、權重寬字打包、FC 照 n_col 打包、門檻、衰減表、範圍檢查、寫檔。

答案都是手算的小例子。在 SaltNET/scripts 目錄執行:python -m pytest tests
"""
import numpy as np
import pytest

from fpga_export import (conv_weight_lines, decay_lines, fc_threshold_lines, fc_weight_lines, hex_line,
                         threshold_lines, write_mem)


# ---- hex_line ----

def test_hex_line_fixed_digits_left_padded():
    # 7 位元 -> ceil(7/4) = 2 個字元,9 位元 -> 3 個字元
    assert hex_line(5, 7) == "05"
    assert hex_line(0x1fd, 9) == "1fd"
    assert hex_line(0, 1) == "0"


@pytest.mark.parametrize("value, width", [(128, 7), (-1, 7), (0, 0)])
def test_hex_line_out_of_range_raises(value, width):
    with pytest.raises(ValueError):
        hex_line(value, width)


# ---- conv 權重 ----

def test_conv_weight_word_tap_order_lowest_bit_first():
    # K=2, b=4,tap0..3 = 3, -1, 0, -7
    # 4 位元二補數:3 -> 0011, -1 -> 1111, 0 -> 0000, -7 -> 1001
    # tap0 在最低位,由高到低是 tap3 tap2 tap1 tap0 = 1001 0000 1111 0011 = 90f3
    assert conv_weight_lines(np.array([[3, -1, 0, -7]]), 1, 2, 4) == ["90f3"]


def test_conv_weight_address_is_out_channel_times_in_channels_plus_in_channel():
    # OC=2、C=2、K=2、b=4。第 o_c 列的第 c*4 + tap 格是 (c, tap) 的權重碼:
    #   o_c 0:c 0 = 3, -1, 0, -7    c 1 = 1, 2, 3, 4
    #   o_c 1:c 0 = 5, 6, 7, -8     c 1 = 0, 0, 0, -1
    # 位址 o_c*2 + c,依序是 (0,0) (0,1) (1,0) (1,1)
    #   (0,0) = 90f3(上一個例子)
    #   (0,1):tap3..tap0 = 4 3 2 1 -> 4321
    #   (1,0):-8 -> 1000 = 8,tap3..tap0 = 8 7 6 5 -> 8765
    #   (1,1):-1 -> f,tap3..tap0 = f 0 0 0 -> f000
    codes = np.array([[3, -1, 0, -7, 1, 2, 3, 4],
                      [5, 6, 7, -8, 0, 0, 0, -1]])
    assert conv_weight_lines(codes, 2, 2, 4) == ["90f3", "4321", "8765", "f000"]


def test_conv_weight_in_channels_not_power_of_two():
    # K=1、C=3,第 o_c 列 = [10*o_c, 10*o_c + 1, 10*o_c + 2],一行一個碼,照 o_c*3 + c 排
    codes = np.array([[0, 1, 2], [10, 11, 12]])
    assert conv_weight_lines(codes, 3, 1, 7) == ["00", "01", "02", "0a", "0b", "0c"]


def test_conv_weight_word_width_not_multiple_of_four():
    # K=3, b=7,寬字 63 位元 -> 16 個字元,最高位元是補的 0
    # 全部 -1:63 個 1 = 0x7fffffffffffffff
    assert conv_weight_lines(np.full((1, 9), -1), 1, 3, 7) == ["7fffffffffffffff"]
    # 只有 tap8 = -63:7 位元二補數 1000001 = 0x41,放在第 8*7 = 56 位元起 -> 0x41 << 56
    codes = np.zeros((1, 9), dtype=np.int32)
    codes[0, 8] = -63
    assert conv_weight_lines(codes, 1, 3, 7) == ["4100000000000000"]


def test_conv_weight_most_negative_code_fits():
    # 7 位元二補數下限 -64 -> 1000000 = 40
    assert conv_weight_lines(np.full((1, 1), -64), 1, 1, 7) == ["40"]


@pytest.mark.parametrize("code", [64, -65])
def test_conv_weight_out_of_range_raises(code):
    with pytest.raises(ValueError):
        conv_weight_lines(np.full((1, 1), code), 1, 1, 7)


@pytest.mark.parametrize("shape", [(8,), (1, 2, 4), (1, 7), (1, 9)])
def test_conv_weight_bad_shape_raises(shape):
    # 要的是 (OC, 2*2*2) = (OC, 8)
    with pytest.raises(ValueError):
        conv_weight_lines(np.zeros(shape, dtype=np.int32), 2, 2, 7)


# ---- FC 權重 ----

def test_fc_weight_word_column_order_lowest_bit_first():
    # n_in=1、n_col=4、b=4,第 0~3 行 = 3, -1, 0, -7,同 conv 的 tap 順序例子
    codes = np.array([3, -1, 0, -7]).reshape(4, 1)
    assert fc_weight_lines(codes, 4, 4) == ["90f3"]


def test_fc_weight_address_is_row_times_in_plus_src():
    # n_out=4、n_in=3(不是 2 的次方)、n_col=2、b=8,codes[i, src] = 10*i + src
    # 第 0 列是神經元 0、1,第 1 列是 2、3,位址 y*3 + src,一個位元組一行,第 0 行在低位元組
    codes = 10 * np.arange(4)[:, None] + np.arange(3)[None, :]
    assert fc_weight_lines(codes, 8, 2) == ["0a00", "0b01", "0c02",     # y=0:codes[0, src], codes[1, src]
                                            "1e14", "1f15", "2016"]     # y=1:codes[2, src], codes[3, src]


def test_fc_weight_last_row_padded_with_zero():
    # n_out=3、n_col=2 -> 2 列,第 1 列第 1 行是空的,補 0
    codes = np.array([5, -1, -2]).reshape(3, 1)
    assert fc_weight_lines(codes, 8, 2) == ["ff05", "00fe"]


def test_fc_weight_word_width_not_multiple_of_four():
    # n_col=3、b=7,寬字 21 位元 -> 6 個字元,全部 -1:21 個 1 = 0x1fffff
    assert fc_weight_lines(np.full((3, 1), -1), 7, 3) == ["1fffff"]


def test_fc_weight_n_col_larger_than_n_out_single_row():
    # n_out=2、n_col=3 -> 1 列,第 2 行補 0:低 14 位元是 1 = 0x003fff
    assert fc_weight_lines(np.full((2, 1), -1), 7, 3) == ["003fff"]


def test_fc_weight_n_col_one_is_one_code_per_line():
    # n_col=1:位址 i*n_in + src
    assert fc_weight_lines(np.array([[1, 2], [3, 4]]), 7, 1) == ["01", "02", "03", "04"]


def test_fc_weight_unpacks_back_to_codes():
    # 輸出層的形狀:n_out=10、b=7,n_col=4 -> 3 列,n_in 用 13。拆回每個欄位要等於輸入,補的位置是 0
    n_out, n_in, n_col, b = 10, 13, 4, 7
    codes = np.random.default_rng(0).integers(-64, 64, size=(n_out, n_in))
    lines = fc_weight_lines(codes, b, n_col)

    assert len(lines) == 3 * n_in
    assert {len(line) for line in lines} == {7}
    unpacked = np.zeros((3 * n_col, n_in), dtype=np.int64)
    for address, line in enumerate(lines):
        y, src = divmod(address, n_in)
        word = int(line, 16)
        for x in range(n_col):
            field = (word >> (x * b)) & ((1 << b) - 1)
            unpacked[y * n_col + x, src] = field - (1 << b) if field >> (b - 1) else field
    np.testing.assert_array_equal(unpacked[:n_out], codes)
    np.testing.assert_array_equal(unpacked[n_out:], 0)


@pytest.mark.parametrize("code", [64, -65])
def test_fc_weight_out_of_range_raises(code):
    with pytest.raises(ValueError):
        fc_weight_lines(np.full((2, 1), code), 7, 2)


@pytest.mark.parametrize("shape", [(3,), (2, 1, 1), (0, 3), (3, 0)])
def test_fc_weight_bad_shape_raises(shape):
    with pytest.raises(ValueError):
        fc_weight_lines(np.zeros(shape, dtype=np.int32), 7, 2)


def test_fc_weight_n_col_less_than_one_raises():
    with pytest.raises(ValueError):
        fc_weight_lines(np.zeros((2, 1), dtype=np.int32), 7, 0)


# ---- 門檻 ----

def test_threshold_lines_twos_complement():
    # 9 位元:5 -> 005,-3 -> 512 - 3 = 509 = 1fd
    assert threshold_lines([5, -3], 9) == ["005", "1fd"]


def test_threshold_lines_single_value_for_shared_threshold():
    # 整層一個門檻:只傳那一個值,寬度 11 位元 -> 300 = 0x12c
    assert threshold_lines([300], 11) == ["12c"]


@pytest.mark.parametrize("value", [256, -257])
def test_threshold_out_of_range_raises(value):
    with pytest.raises(ValueError):
        threshold_lines([value], 9)


def test_fc_threshold_lines_packed_per_row():
    # n_out=3、n_col=2、w=9,寬字 18 位元 -> 5 個字元
    # 第 0 列:5 在低 9 位元,-3 -> 509 = 0x1fd 放在第 9 位元起 -> 0x1fd << 9 | 5 = 0x3fa05
    # 第 1 列:7,第 1 行補 0
    assert fc_threshold_lines(np.array([5, -3, 7]), 9, 2) == ["3fa05", "00007"]


def test_fc_threshold_n_col_larger_than_n_out_single_row():
    # n_out=2、n_col=3、w=9,寬字 27 位元 -> 7 個字元:1 | 2 << 9 = 0x401,第 2 行補 0
    assert fc_threshold_lines(np.array([1, 2]), 9, 3) == ["0000401"]


@pytest.mark.parametrize("value", [256, -257])
def test_fc_threshold_out_of_range_raises(value):
    with pytest.raises(ValueError):
        fc_threshold_lines(np.full(3, value), 9, 2)


@pytest.mark.parametrize("shape", [(), (2, 2), (0,)])
def test_fc_threshold_bad_shape_raises(shape):
    with pytest.raises(ValueError):
        fc_threshold_lines(np.zeros(shape, dtype=np.int32), 9, 2)


def test_fc_threshold_n_col_less_than_one_raises():
    with pytest.raises(ValueError):
        fc_threshold_lines(np.array([1, 2]), 9, 0)


# ---- 衰減表 ----

def test_decay_lines_unsigned():
    # f_a = 6 -> 2 個字元:60 = 3c,56 = 38,1 = 01
    assert decay_lines([60, 56, 1], 6) == ["3c", "38", "01"]


@pytest.mark.parametrize("value", [64, -1])
def test_decay_out_of_range_raises(value):
    with pytest.raises(ValueError):
        decay_lines([value], 6)


# ---- 寫檔 ----

def test_write_mem_one_value_per_line_with_unix_newline(tmp_path):
    path = tmp_path / "x.mem"
    write_mem(path, ["3c", "38"])
    assert path.read_bytes() == b"3c\n38\n"
