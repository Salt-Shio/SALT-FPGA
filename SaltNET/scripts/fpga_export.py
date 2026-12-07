"""量化層的權重碼、門檻、衰減表打包成 RTL 用 $readmemh 讀的 hex 文字檔的每一行。

這支只管「一行放什麼」:輸入是陣列,輸出是字串列表,不讀量化模型檔(那是 export_mem.py 的事)。
格式規格:
- conv 權重:SaltConv Part 3 權重讀取與 tap 選擇
- conv 門檻、衰減表:SaltConv Part 5 膜電位更新
- FC 權重、門檻、衰減表:SaltFC Part 1 訓練端匯出
- 整層一個門檻(SHARED_THRESHOLD = 1):SaltFC Part 8 pipeline 整合
FC 的權重、門檻照硬體參數 n_col(每列幾顆神經元)接成寬字,換 n_col 要重新匯出。
"""
import os
from collections.abc import Sequence
from pathlib import Path

import numpy as np


def hex_line(value: int, width: int) -> str:
    """width 位元無號值寫成一行 hex,固定 ceil(width/4) 個字元,左邊補 0。

    width 小於 1、或 value 不在 0 ~ 2**width - 1 時 raise ValueError。
    """
    if width < 1:
        raise ValueError(f"位元寬要至少 1,拿到 {width}")
    if not 0 <= value < (1 << width):
        raise ValueError(f"{value} 超出 {width} 位元無號範圍")
    return f"{value:0{(width + 3) // 4}x}"


def twos_complement(value: int, width: int) -> int:
    """有號整數 -> width 位元二補數的無號值。範圍檢查由呼叫端做。"""
    return int(value) & ((1 << width) - 1)


def _checked_signed(values: np.ndarray, width: int, what: str) -> np.ndarray:
    """values 超出 width 位元二補數範圍、或 width 小於 1 時 raise ValueError,否則轉成 python int 的 object 陣列。"""
    if width < 1:
        raise ValueError(f"{what}的位元寬要至少 1,拿到 {width}")
    values = np.asarray(values)
    low, high = -(1 << (width - 1)), (1 << (width - 1)) - 1
    if values.size and (values.min() < low or values.max() > high):
        raise ValueError(f"{what} 範圍 {values.min()} ~ {values.max()} 超出 {width} 位元二補數 "
                         f"{low} ~ {high}")
    return values.astype(object)


def _packed_word_lines(fields: np.ndarray, field_width: int) -> list[str]:
    """(n_words, n_fields) 有號整數 -> 一個寬字一行。

    每欄 field_width 位元二補數,第 j 欄從第 j*field_width 位元起,第 0 欄在最低位。範圍檢查由呼叫端做。
    """
    word_width = fields.shape[1] * field_width
    lines = []
    for row in fields:
        word = 0
        for column, value in enumerate(row):
            word |= twos_complement(value, field_width) << (column * field_width)
        lines.append(hex_line(word, word_width))
    return lines


def conv_weight_lines(weight_codes: np.ndarray, in_channels: int, kernel_size: int, weight_width: int) -> list[str]:
    """conv 權重碼 -> 權重檔的每一行,一行一個位址。

    weight_codes: (OC, C*K*K) 整數權重碼,第 o_c 列的第 c*K*K + k_y*K + k_x 格是 o_c 對 (c, k_y, k_x) 的權重。
    位址 o_c*C + c;寬字 K*K*weight_width 位元,tap k_y*K + k_x 從第 (k_y*K + k_x)*weight_width 位元起。
    weight_codes 不是 2 維、第二維不是 in_channels*kernel_size**2、或有值超出 weight_width 位元二補數範圍時
    raise ValueError。
    """
    weight_codes = np.asarray(weight_codes)
    taps_per_channel = kernel_size * kernel_size
    if weight_codes.ndim != 2 or weight_codes.shape[1] != in_channels * taps_per_channel:
        raise ValueError(f"weight_codes 要是 (OC, {in_channels}*{kernel_size}*{kernel_size}),"
                         f"拿到形狀 {weight_codes.shape}")
    codes = _checked_signed(weight_codes, weight_width, "權重碼")
    return _packed_word_lines(codes.reshape(-1, taps_per_channel), weight_width)


def _neuron_rows(values: np.ndarray, n_col: int) -> np.ndarray:
    """逐神經元的值 (n_out, ...) -> (n_row, n_col, ...),n_row = ceil(n_out / n_col)。

    神經元 i 在第 i // n_col 列第 i % n_col 行,最後一列空的位置補 0。n_col 小於 1 時 raise ValueError。
    """
    if n_col < 1:
        raise ValueError(f"n_col 要至少 1,拿到 {n_col}")
    n_out = values.shape[0]
    n_row = -(-n_out // n_col)
    padded = np.zeros((n_row * n_col, *values.shape[1:]), dtype=object)
    padded[:n_out] = values
    return padded.reshape(n_row, n_col, *values.shape[1:])


def fc_weight_lines(weight_codes: np.ndarray, weight_width: int, n_col: int) -> list[str]:
    """FC 權重碼 -> 權重檔的每一行,一行一個位址。

    weight_codes: (n_out, n_in) 整數權重碼,weight_codes[i, src]。神經元 i = y*n_col + x 排在第 y 列第 x 行。
    位址 y*n_in + src;寬字 n_col*weight_width 位元,第 x 行的 weight_codes[y*n_col + x, src] 從第 x*weight_width 位元起,
    最後一列空的位置補 0。共 n_in * ceil(n_out / n_col) 行。
    weight_codes 不是 2 維、有一維是 0、有值超出 weight_width 位元二補數範圍、或 n_col 小於 1 時 raise ValueError。
    """
    weight_codes = np.asarray(weight_codes)
    if weight_codes.ndim != 2 or weight_codes.size == 0:
        raise ValueError(f"weight_codes 要是 (n_out, n_in) 而且兩維都至少 1,拿到形狀 {weight_codes.shape}")
    codes = _checked_signed(weight_codes, weight_width, "權重碼")
    rows = _neuron_rows(codes, n_col)                      # (n_row, n_col, n_in)
    words = rows.transpose(0, 2, 1).reshape(-1, n_col)     # 第 y*n_in + src 個寬字
    return _packed_word_lines(words, weight_width)


def fc_threshold_lines(v_th: np.ndarray, membrane_width: int, n_col: int) -> list[str]:
    """FC 逐神經元門檻 -> 門檻檔的每一行,第 y 行是第 y 列 n_col 顆神經元的門檻。

    v_th: (n_out,) 整數門檻。
    寬字 n_col*membrane_width 位元,第 x 行的門檻 membrane_width 位元二補數,從第 x*membrane_width 位元起,
    最後一列空的位置補 0。共 ceil(n_out / n_col) 行。
    v_th 不是 1 維或是空的、有值超出 membrane_width 位元二補數範圍、或 n_col 小於 1 時 raise ValueError。
    """
    v_th = np.asarray(v_th)
    if v_th.ndim != 1 or v_th.size == 0:
        raise ValueError(f"v_th 要是 (n_out,) 而且至少 1 顆,拿到形狀 {v_th.shape}")
    values = _checked_signed(v_th, membrane_width, "門檻")
    return _packed_word_lines(_neuron_rows(values, n_col), membrane_width)


def threshold_lines(thresholds: Sequence[int] | np.ndarray, membrane_width: int) -> list[str]:
    """門檻 -> 門檻檔的每一行,一個值一行,membrane_width 位元二補數。

    conv 逐 output channel 一行:傳 (OC,) 的 v_th。整層一個門檻(SHARED_THRESHOLD = 1)的 conv、FC 只有一行:傳只含
    那一個值的列表。有值超出 membrane_width 位元二補數範圍時 raise ValueError。
    """
    values = _checked_signed(thresholds, membrane_width, "門檻")
    return [hex_line(twos_complement(v, membrane_width), membrane_width) for v in values]


def decay_lines(decay_table: Sequence[int] | np.ndarray, decay_frac_width: int) -> list[str]:
    """衰減表 -> 衰減檔的每一行,第 dt-1 行是 A[dt],decay_frac_width 位元無號。

    有值超出 0 ~ 2**decay_frac_width - 1 時 raise ValueError。
    """
    return [hex_line(int(v), decay_frac_width) for v in np.asarray(decay_table)]


def write_mem(path: str | os.PathLike, lines: Sequence[str]) -> None:
    """一行一個值寫成文字檔,換行固定用 \\n(用 bytes 寫,Windows 也不會變 \\r\\n)。"""
    Path(path).write_bytes("".join(f"{line}\n" for line in lines).encode("ascii"))
