"""整層、整條網路的答案腳本用 salt 整數版跑網路:交回每層的輸出事件流、最後的 V̂、逐步軌跡。

只用 salt 公開的:建輸入事件、整批跑(容量自動放大,放不下就重跑)、網路 forward。
樣本用 data 讀 N-MNIST,拿到的 (x, y, c, t) 原樣用,不經 example。
salt、data 在訓練端 repo 裡,main 先呼叫 setup_salt;這裡的 import 都在函式裡,import 這個模組不需要 salt。
"""
import sys
from functools import partial
from pathlib import Path

import numpy as np


def setup_salt(training_repo: Path) -> None:
    """固定用 CPU(運算量不大,不去佔 GPU 記憶體,GPU 可能正在跑訓練),把訓練端放進 sys.path。"""
    import jax
    jax.config.update("jax_platforms", "cpu")
    sys.path.insert(0, str(Path(training_repo).resolve()))


def load_test_events(count: int, seed: int, max_events: int) -> list[np.ndarray]:
    """test 用 seed 抽 count 筆,每筆取前 max_events 筆事件,回傳每筆樣本一個 (n, 4) 的 (x, y, c, t),n 是真事件數。"""
    from data.nmnist import load_split
    split = load_split("test", count, seed, max_events)
    return [np.stack([split.x[i, :n], split.y[i, :n], split.c[i, :n], split.times[i, :n]], axis=1).astype(np.int64)
            for i, n in enumerate(split.n_real_events)]


def flatten_sources(events: np.ndarray, input_shape: tuple[int, int, int]) -> np.ndarray:
    """(n, 4) 的 (x, y, c, t) -> 來源編號 c*H*W + y*W + x,input_shape 是 (C, H, W)。"""
    return np.ravel_multi_index((events[:, 2], events[:, 1], events[:, 0]), input_shape).astype(np.int64)


def _collect(events, output, *, trace: bool) -> dict:
    """整批跑交給 salt 的計算:把每層要的陣列挑出來,在編譯過的函式裡做,只有這些搬出來。"""
    collected = {}
    for name, layer in output.layers.items():
        item = {"v_final": layer.result.v_final}
        if layer.out_events is not None:
            item.update(out_times=layer.out_events.times, out_sources=layer.out_events.sources,
                        n_out=layer.out_events.n_real_events)
        if trace:
            item.update(v_steps=layer.result.v_steps, fired=layer.result.fired, step_times=layer.step_times,
                        step_is_real=layer.step_is_real)
        collected[name] = item
    return collected


# 整批跑把 forward 跟計算一起編譯,同一個函式物件才會沿用編譯結果,所以兩種各建一次
_COLLECTORS = {False: partial(_collect, trace=False), True: partial(_collect, trace=True)}


class SaltRunner:
    """一個網路跟它的量化參數:一筆一筆樣本跑,容量放大過的留著,下一筆接著用。"""

    def __init__(self, network, params: dict):
        from salt.run.capacity import CapacityHandler
        self.network = network
        self.params = params
        self.handler = CapacityHandler(network)

    def run(self, times: np.ndarray, sources: np.ndarray, *, trace: bool, length: int | None = None) -> dict:
        """一筆樣本跑過網路,回傳 {層名: {...}}。

        times、sources: (n,) 真事件的時間(整數毫秒)、來源編號(輸入形狀照列優先攤平)。
        length: 輸入事件的長度,預設 n(至少 1)。同一個網路每筆樣本用同樣的長度,編譯結果才沿用。
        每層的值(numpy,去掉空位):
            v_final (神經元數,)、out_times、out_sources (n_out,)(不 fire 的層沒有這兩個)
            trace=True 時另有 v_steps、step_times (神經元數, 欄數)、fired、step_is_real
        """
        from salt.events import make_input_events
        from salt.run.batches import int_run_batches
        n = len(times)
        length = max(n, 1) if length is None else length
        if n > length:
            raise ValueError(f"事件 {n} 筆放不進長度 {length}")
        padded_times = np.zeros((1, length), dtype=np.int64)
        padded_sources = np.zeros((1, length), dtype=np.int64)
        padded_times[0, :n] = times
        padded_sources[0, :n] = sources
        events = make_input_events(padded_times, padded_sources, np.array([n]), self.network.input_shape)
        parts = int_run_batches(self.handler, self.params, events, batch_size=1, compute=_COLLECTORS[trace],
                                trace=trace)
        layers = {}
        for name, item in parts[0].items():
            layer = {key: np.asarray(value)[0] for key, value in item.items()}
            if "n_out" in layer:
                n_out = int(layer.pop("n_out"))
                layer["out_times"] = layer["out_times"][:n_out].astype(np.int64)
                layer["out_sources"] = layer["out_sources"][:n_out].astype(np.int64)
            layers[name] = layer
        return layers
