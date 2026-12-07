"""答案腳本共用的規格定義:照 SaltNET 的設計文件寫的純 numpy 版本,不依賴訓練端。

小電路的答案自己照規格算,整層、整條網路的答案才拿訓練端 salt 跑出來的結果核對。
每個函式對應的規格寫在 docstring。
"""
import numpy as np


def axis_candidates(coords: np.ndarray, kernel_size: int, stride: int, padding: int, candidate_count: int,
                    out_size: int) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """單軸(y 或 x)每筆事件的 candidate_count 個候選輸出位置 o、合不合法、kernel 位置 tap。

    規格:模型運作/整數.md 第 4 節。從 o_min = ceil((i + P - K + 1) / S) 往上列 candidate_count = ceil(K / S) 個,
    o 合法的條件是 o <= floor((i + P) / S)、o >= 0、o < out_size,tap = i - o*S + P。
    coords: (n_events,) 事件在這一軸的座標 i。
    回傳 (o, valid, tap),形狀都是 (n_events, candidate_count)。
    """
    coords = np.asarray(coords, dtype=np.int64)
    first = (coords + padding - kernel_size + 1 + stride - 1) // stride
    last = (coords + padding) // stride
    out = first[:, None] + np.arange(candidate_count, dtype=np.int64)[None, :]
    valid = (out <= last[:, None]) & (out >= 0) & (out < out_size)
    tap = coords[:, None] - out * stride + padding
    return out, valid, tap
