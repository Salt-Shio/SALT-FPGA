"""產生 tb_salt_fc_stale_clear.sv 的參考答案:整層 SaltFC 開過期標記(STALE_CLEAR = 1),一條不 reset 的輸入,
FC 兩筆輸入之間刻意隔很久,時間位寬縮成 STREAM_TIME_WIDTH,讓時間戳記真的繞回(docs/SNN/Todo「時間處理 → T4」)。

目標:FC 隔超過一圈才收到下一筆事件時,那筆事件 10 顆神經元照樣跟訓練端對上(全部完全衰減)。
- 訓練端用完整的時間(不繞回)算,所以它的答案就是正確答案;硬體的時間只有 STREAM_TIME_WIDTH 位元,
  答案檔裡的時間都寫 mod 2^W(W = STREAM_TIME_WIDTH)。
- 沒有標記時會算錯的事件:真實隔了 2^W 以上、繞回後算出的 Δt 落在 0~Δt_max(A 不是 0),而且之前的電位不是 0。
  繞回後算出的 Δt 超過 Δt_max 時查表本來就是 A = 0,有沒有標記都對。
  這支腳本用同一個訓練端函式,拿繞回後的 Δt 再算一次每筆事件,數出哪幾筆會不同,要剛好是 GAP_CASES 裡標了
  「會錯」的那幾段的第一筆;testbench 拿掉標記時要 FAIL(反向測試)。

輸入(一條,中間不 reset):先一段 BURST_EVENTS 筆的密集事件把電位累積起來,之後 GAP_CASES 每一項一段:
跟上一筆隔那麼久的一筆,再接 BURST_EVENTS - 1 筆密集事件(彼此隔 0~BURST_MAX_GAP ms)。
隔很久那筆後面緊接的事件,testbench 會馬上送進 FIFO:n_col 小(列多)時前一筆的最後幾列還在管線裡,下一筆就拿進來了,
測得到「每一列自己帶標記」。src 用固定 seed 的亂數。

testbench 怎麼讓「現在」往前走(網路裡是 conv1 一直收到不會傳到 FC 的事件)由 testbench 自己決定,不影響答案;
前提(SaltFC 檔頭)也在 testbench 每拍檢查。

參數組:訓練端 out 層(不 fire)繞回版、飽和版,n_col = 4(10 顆分 3 列)、1(10 列),TIME_WIDTH = STREAM_TIME_WIDTH。
權重、衰減表用訓練端 model.npz 的,權重檔、衰減表檔用訓練端 salt_core.fpga_export 的函式寫(同 gen_salt_fc_ref.py),
n_col = 4 時要跟 sources_1/mem 匯出的 out_*.mem 相同。

答案檔一個參數組一個,格式同 gen_salt_fc_ref.py 不 fire 的層(整條輸入是一筆 sample),只有 in 行多一欄完整時間:
    in <src> <t mod 2^W> <t>      testbench 用完整時間決定「現在」怎麼往前走
答案檔、資料檔的檔名主體是 salt_fc_stale_clear_IN<n_in>_OUT<n_out>_COL<n_col>_IV<i_V>_FV<f_V>_RD<round>_SAT<saturate>,
跟 gen_salt_fc_ref.py 的檔名分開(n_col、量化相同時答案不同)。

用法(WSL,conda 環境 jax,在 scripts/fc 目錄執行):
    python gen_salt_fc_stale_clear_ref.py \
        --training-repo /mnt/d/Project/Spiking-Affine-Lazy-Training \
        --out-dir /mnt/d/Project/SALT-FPGA/SaltNET/SaltNET.srcs/sim_1/new/fc/ref
"""
import argparse
import dataclasses
import sys
from pathlib import Path

import numpy as np

SCRIPTS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS_DIR / "fc"))
sys.path.insert(0, str(SCRIPTS_DIR))   # scripts/:quant_versions.py
import gen_salt_fc_ref as fc_ref  # noqa: E402
from quant_versions import QUANT_RUN_DIR, SATURATE_VERSION, WRAP_VERSION  # noqa: E402

STREAM_TIME_WIDTH = 11   # W:2,048 ms 繞回,標記門檻 2^(W-1) = 1,024
SEED = 0
BURST_EVENTS = 12        # 每段幾筆(含隔很久的那一筆)
BURST_MAX_GAP = 8        # 段內相鄰兩筆最多隔幾 ms(0 也會抽到:同一個時間戳記)
FIRST_EVENT_TIME = 3

# (跟上一筆隔幾 ms, 沒有標記時這一筆會不會算錯, 說明);W = 11,一圈 2,048,Δt_max = 75
GAP_CASES = (
    (2048, True, "隔一圈整:繞回後算成 Δt = 0,沒有標記時 A = 1.0,完全不衰減"),
    (2100, True, "繞回後 Δt = 52"),
    (2123, True, "繞回後 Δt = 75 = Δt_max:會錯的上限"),
    (2124, False, "繞回後 Δt = 76:查表本來就 A = 0"),
    (600, False, "不到門檻、不標記;Δt 超過 Δt_max,A = 0"),
    (4106, True, "隔兩圈,繞回後 Δt = 10"),
    (1500, False, "超過門檻、不到一圈:會標記,但 Δt 本來就算得對(A = 0),標記不能改到結果"),
    (50, False, "Δt 在表內,不標記,正常衰減"),
    (6149, True, "隔三圈,繞回後 Δt = 5"),
)


@dataclasses.dataclass(frozen=True)
class StaleClearParamSet(fc_ref.ParamSet):
    """跟 gen_salt_fc_ref.ParamSet 相同,只有檔名主體不同(答案、資料檔跟一般整層測試分開)。"""

    @property
    def stem(self) -> str:
        return (f"salt_fc_stale_clear_IN{self.in_neurons}_OUT{self.out_neurons}_COL{self.neurons_per_row}"
                f"_IV{self.membrane_int_width}_FV{self.membrane_frac_width}_RD{self.round_enabled}"
                f"_SAT{self.saturate_enabled}")


# (量化資料夾, 參數);跟 run_tb_salt_fc_stale_clear.tcl 的清單一致
PARAM_SETS = [
    (WRAP_VERSION, StaleClearParamSet(1296, 10, 4, STREAM_TIME_WIDTH, 7, 14, 0, 6, 75, 1, 0, 0)),
    (WRAP_VERSION, StaleClearParamSet(1296, 10, 1, STREAM_TIME_WIDTH, 7, 14, 0, 6, 75, 1, 0, 0)),
    (SATURATE_VERSION, StaleClearParamSet(1296, 10, 4, STREAM_TIME_WIDTH, 7, 11, 0, 6, 75, 1, 1, 0)),
    (SATURATE_VERSION, StaleClearParamSet(1296, 10, 1, STREAM_TIME_WIDTH, 7, 11, 0, 6, 75, 1, 1, 0)),
]


def build_events(in_neurons: int) -> tuple[np.ndarray, list[int]]:
    """整條輸入 (n, 2) 的 (src, t),t 是完整時間;另外回傳每一段隔很久那一筆的位置(跟 GAP_CASES 同順序)。"""
    rng = np.random.default_rng(SEED)
    times = [FIRST_EVENT_TIME]
    case_starts = []

    def add_burst(event_count: int) -> None:
        for gap in rng.integers(0, BURST_MAX_GAP + 1, size=event_count):
            times.append(times[-1] + int(gap))

    add_burst(BURST_EVENTS - 1)
    for gap, _, _ in GAP_CASES:
        case_starts.append(len(times))
        times.append(times[-1] + gap)
        add_burst(BURST_EVENTS - 1)
    sources = rng.integers(0, in_neurons, size=len(times))
    return np.stack([sources, np.array(times, dtype=np.int64)], axis=1), case_starts


def wrapped_mismatches(model: fc_ref.LayerModel, events: np.ndarray) -> list[int]:
    """沒有標記時會算錯的事件:每筆事件照正確的前一個狀態,拿完整時間的 Δt 跟繞回後的 Δt 各算一次,不同的位置。"""
    p = model.params
    period = 1 << p.time_width
    membrane = np.zeros(p.out_neurons, dtype=np.int32)
    last_time = 0
    mismatches = []
    for event_index, (src, t) in enumerate(events):
        q_code = model.q[:, src].astype(np.int32)
        results = []
        for delta in (int(t) - last_time, (int(t) - last_time) % period):
            v_final, _, _ = model.update(membrane, np.full(p.out_neurons, delta, dtype=np.int32), q_code,
                                         model.threshold_codes)
            results.append(np.asarray(v_final))
        if not np.array_equal(results[0], results[1]):
            mismatches.append(event_index)
        membrane = results[0]
        last_time = int(t)
    return mismatches


def sample_lines(params: StaleClearParamSet, events: np.ndarray, loop_result: dict) -> list[str]:
    """同 gen_salt_fc_ref.sample_lines,時間寫 mod 2^W,in 行多一欄完整時間。"""
    period = 1 << params.time_width
    cycle_text = " ".join(str(count) for count in loop_result["cycle_counts"])
    lines = [f"sample {len(events)} {len(loop_result['outputs'])} {params.out_neurons} {cycle_text}"]
    lines += [f"in {src} {t % period} {t}" for src, t in events]
    lines += [f"update {t % period} " + " ".join(str(membrane) for membrane in update)
              for (_, t), update in zip(events, loop_result["updates"])]
    lines += [f"state {neuron} {membrane}" for neuron, membrane in enumerate(loop_result["membrane"])]
    return lines


def build_references(training: dict, training_repo: Path, out_dir: Path) -> None:
    events, case_starts = build_events(PARAM_SETS[0][1].in_neurons)
    expected_mismatches = [start for start, (_, wrong, _) in zip(case_starts, GAP_CASES) if wrong]
    for version, params in PARAM_SETS:
        model_file = training["load_quantized"](training_repo / QUANT_RUN_DIR / version / "model.npz")
        fc_layer, model = fc_ref.trained_layer_model(training, model_file, version, params)
        fc_ref.write_data_files(training, out_dir, params, model.q, model.decay_table, None)
        fc_ref.check_exported_files(training, version, params, out_dir)

        raw = training["InputEvents"].checked(events[:, 1], events[:, 0], len(events))
        stream = training["Network"](input_shape=(params.in_neurons,), layers=(fc_layer,)).input_stream(raw)
        output = model.official_forward(fc_layer, stream)
        loop_result = model.run_events(events)
        fc_ref.check_against_official(model, events, loop_result, output)

        mismatches = wrapped_mismatches(model, events)
        if mismatches != expected_mismatches:
            raise RuntimeError(f"{params.stem}:沒有標記時會算錯的事件 {mismatches},GAP_CASES 標的是 {expected_mismatches}")
        fc_ref.write_lines(out_dir / f"{params.stem}.txt", sample_lines(params, events, loop_result) + ["end 1"])
        print(f"{params.stem}.txt: 輸入 {len(events)} 筆、到 {int(events[-1, 1])} ms,"
              f"沒有標記時會算錯的事件 {len(mismatches)} 筆 {mismatches},"
              f"碰到暫存器範圍 {loop_result['overflow_count']} 次")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--training-repo", required=True, type=Path, help="Spiking-Affine-Lazy-Training 的根目錄")
    parser.add_argument("--out-dir", required=True, type=Path, help="參考答案、資料檔輸出目錄")
    args = parser.parse_args()

    training = fc_ref.load_training(args.training_repo)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    build_references(training, args.training_repo, args.out_dir)


if __name__ == "__main__":
    main()
