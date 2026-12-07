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


def unravel_conv_source(sources: np.ndarray, rows: int, cols: int) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """攤平的來源編號 c*H*W + y*W + x -> (x, y, c)。

    規格:輸入形狀照列優先攤平(訓練端 系統架構 第 3 項)。rows 是 H,cols 是 W。
    sources: 任意形狀的整數陣列。回傳 (x, y, c),形狀同 sources。
    """
    sources = np.asarray(sources, dtype=np.int64)
    plane = rows * cols
    return sources % cols, sources % plane // cols, sources // plane


def spike_order(neurons) -> list[int]:
    """同一筆輸入事件讓這幾顆神經元 fire,送出的順序:照神經元編號由小到大。

    規格:SaltFC管線.md 第 2 節。不同事件的 spike 照事件先後排,這個函式只管同一筆事件內。
    """
    return sorted(neurons)


def decay_lookup(delta_time: np.ndarray, decay_table: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Δt 查衰減表,回傳 (衰減碼 A, 是不是同一毫秒)。

    規格:模型運作/整數.md 第 3 節 ①。表的第 Δt-1 格是 A[Δt]:Δt 超過表深度時 A = 0,Δt = 0 不衰減
    (是不是同一毫秒由第二個回傳值告訴後面,A 在 Δt = 0 時沒有意義)。
    delta_time: 整數陣列,要 >= 0。
    """
    delta_time = np.asarray(delta_time, dtype=np.int64)
    table = np.asarray(decay_table, dtype=np.int64)
    code = np.where(delta_time > len(table), 0, table[np.clip(delta_time - 1, 0, len(table) - 1)])
    return code, delta_time == 0


def neuron_update(weight_code: np.ndarray, membrane: np.ndarray, decay_code: np.ndarray, is_same_time: np.ndarray,
                  threshold: np.ndarray | None, *, f_a: int, f_V: int, membrane_width: int, round_mode: str,
                  overflow_mode: str) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """一筆事件的整數更新,回傳 (fitted, spike, new_membrane, overflowed)。

    規格:模型運作/整數.md 第 3 節 ②~④:
        D = r(A * V̂),同一毫秒時 D = V̂,r 是 (x + c) >> f_a,round 的 c = 2^(f_a-1)、truncate 的 c = 0
        U = D + 權重碼 * 2^f_V
        V̂' = 把 U 寫回 membrane_width 位元有號暫存器:wrap 取低位元(超出時翻號)、saturate 夾在上下限
        spike = V̂' >= 門檻(比的是溢位處理之後的值),fire 時 new_membrane = 0,否則 V̂'
    threshold 是 None 時不 fire,new_membrane = V̂'。fitted 就是 V̂'。
    overflowed 是布林陣列:U 超出暫存器範圍(兩種溢位處理都算)。
    輸入都是整數陣列(同形狀),round_mode 是 "round" 或 "truncate",overflow_mode 是 "wrap" 或 "saturate"。
    """
    weight_code = np.asarray(weight_code, dtype=np.int64)
    membrane = np.asarray(membrane, dtype=np.int64)
    correction = (1 << (f_a - 1)) if round_mode == "round" else 0
    decayed = np.where(is_same_time, membrane, (np.asarray(decay_code, dtype=np.int64) * membrane + correction) >> f_a)
    unfitted = decayed + weight_code * (1 << f_V)
    half = 1 << (membrane_width - 1)
    overflowed = (unfitted < -half) | (unfitted >= half)
    if overflow_mode == "saturate":
        fitted = np.clip(unfitted, -half, half - 1)
    else:
        low_bits = unfitted & ((1 << membrane_width) - 1)
        fitted = np.where(low_bits >= half, low_bits - (1 << membrane_width), low_bits)
    if threshold is None:
        return fitted, np.zeros_like(fitted), fitted, overflowed
    spike = (fitted >= np.asarray(threshold, dtype=np.int64)).astype(np.int64)
    return fitted, spike, np.where(spike == 1, 0, fitted), overflowed
