"""產生 tb_event_player_*.sv(清單見 run_tb_event_player.tcl)的輸入:每個情境一個檔,加一個情境清單。

播放器 EventPlayer 從輸入 BRAM 讀事件、照事件時間送出(串通 PS-PL Part 1 播放器 spec)。
這裡只產生 BRAM 的內容跟 k;每筆該在哪一拍送出,testbench 照 spec 實作規則的公式自己算
(播放器才有的規則,訓練端沒有對應的函式)。

事件字 64 位元,照 EvtDecoder 的排法(EventProcessor.sv 第 143 行):
    位元 56~46 是 x,45~35 是 y,34 是極性,33~0 是時間(µs)。
    手寫的情境在位元 63~57 放隨機值:播放器整個字原樣送出,這樣送錯位元才看得出來。
    N-MNIST 的情境位元 63~57 補 0,跟 EvtDecoder 相同。

情境(檔名 event_player_<名字>.txt):
    example_k2         spec 逐拍表的例子:t = 10, 14, 14,k = 2。第 1 筆被時間表卡住、第 2 筆被讀一筆送一筆卡住
    same_time_k3       6 筆同一 µs
    single_k255        N = 1,k 最大
    gaps_k255          間隔有 0、1、幾百、約 2 萬 µs,k 最大
    large_time_k1      t_0 = 2^33 + 5(時間的高位元有值),k = 1
    nmnist_k125        N-MNIST test 用 seed 0 抽的第 0 筆,前 2000 個事件(跟整條網路的答案同一筆),k = 125(上板時脈)
    nmnist_k1          同一筆,k = 1(時間表最密,讀一筆送一筆卡住的筆數最多)

N-MNIST 的 µs 時間:訓練端讀檔時直接換成 ms(data/nmnist.py),拿不到 µs,這裡照同一套規則重讀原始檔:
    Test/0~9 子資料夾的 .bin 照(數字, 檔名)排、seed 0 打亂取第 0 筆、每筆事件 5 bytes。
    寫檔前確認 floor(t_us / 1000) 跟 x、y、c 都等於訓練端 load_split 讀出來的,確認是同一筆、同一批事件。

輸出格式(一行一個欄位組,十進位,事件字是 16 位十六進位):
    event_player_cases.txt:一行一個情境檔名
    event_player_<名字>.txt:
        cycles_per_us <k>
        count <N>
        event <16 位十六進位>   × N

用法(WSL,conda 環境 jax,在 scripts/board 目錄執行):
    python gen_event_player_mem.py \
        --training-repo /mnt/d/Project/SALT/Spiking-Affine-Lazy-Training \
        --out-dir /mnt/d/Project/SALT/SALT-FPGA/SaltNET/SaltNET.srcs/sim_1/new/board/ref
"""
import argparse
import sys
from pathlib import Path

import numpy as np

SCRIPTS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS_DIR / "conv"))
sys.path.insert(0, str(SCRIPTS_DIR))
import gen_salt_conv_ref as conv_ref  # noqa: E402  test 抽樣的種子、每筆取幾個事件,跟整條網路的答案相同
import salt_runner  # noqa: E402

SEED = 0                 # 手寫情境位元 63~57 的隨機值
TIME_WIDTH = 34          # 事件字位元 33~0
COORD_WIDTH = 11         # x、y 各 11 位元
NMNIST_EVENT_BYTES = 5   # N-MNIST 原始檔一筆事件幾 bytes
NMNIST_CLASSES = 10
CASES_FILE = "event_player_cases.txt"


def event_word(x: int, y: int, polarity: int, time_us: int, high_bits: int = 0) -> int:
    """照 EvtDecoder 的排法組成 64 位元的事件字;high_bits 放位元 63~57。"""
    if not (0 <= x < 2 ** COORD_WIDTH and 0 <= y < 2 ** COORD_WIDTH and polarity in (0, 1)
            and 0 <= time_us < 2 ** TIME_WIDTH and 0 <= high_bits < 2 ** 7):
        raise ValueError(f"欄位超出範圍:x={x} y={y} p={polarity} t={time_us} high={high_bits}")
    return (high_bits << 57) | (x << 46) | (y << 35) | (polarity << 34) | time_us


def hand_case_words(rng: np.random.Generator, times_us: list[int]) -> list[int]:
    """手寫情境:時間照給的,x、y 落在相機範圍 0~319,極性、位元 63~57 隨機。"""
    return [event_word(int(rng.integers(0, 320)), int(rng.integers(0, 320)), int(rng.integers(0, 2)), time_us,
                       int(rng.integers(1, 2 ** 7)))
            for time_us in times_us]


def nmnist_test_file(training_repo: Path, seed: int, sample_index: int = 0) -> Path:
    """訓練端 load_split("test", ..., seed, ...) 抽出的第 sample_index 筆是哪個檔:照 data/nmnist.py 的列檔、抽樣規則。"""
    test_dir = training_repo / "data" / "datasets" / "N-MNIST" / "Test"
    files: list[Path] = []
    for digit in range(NMNIST_CLASSES):
        digit_dir = test_dir / str(digit)
        if not digit_dir.is_dir():
            raise FileNotFoundError(f"找不到 {digit_dir}")
        files.extend(sorted(digit_dir.glob("*.bin")))
    picked = np.random.default_rng(seed).permutation(len(files))[sample_index]
    return files[picked]


def nmnist_words(training_repo: Path, sample_index: int = 0) -> list[int]:
    """N-MNIST test 抽出的第 sample_index 筆的前 MAX_EVENTS 個事件,時間用 µs;跟訓練端讀出來的對過才回傳。"""
    raw = np.fromfile(nmnist_test_file(training_repo, conv_ref.TEST_SEED, sample_index), dtype=np.uint8)
    if raw.size % NMNIST_EVENT_BYTES != 0:
        raise ValueError(f"N-MNIST 檔有 {raw.size} bytes,不是 {NMNIST_EVENT_BYTES} 的倍數")
    raw = raw.reshape(-1, NMNIST_EVENT_BYTES).astype(np.int64)[:conv_ref.MAX_EVENTS]
    x, y, polarity = raw[:, 0], raw[:, 1], raw[:, 2] >> 7
    time_us = ((raw[:, 2] & 0x7F) << 16) | (raw[:, 3] << 8) | raw[:, 4]

    official = salt_runner.load_test_events(sample_index + 1, conv_ref.TEST_SEED, conv_ref.MAX_EVENTS)[sample_index]   # (n, 4) 的 (x, y, c, t_ms)
    mine = np.stack([x, y, polarity, time_us // 1000], axis=1)
    if mine.shape != official.shape or not np.array_equal(mine, official):
        raise RuntimeError("重讀的 N-MNIST 事件跟訓練端 load_split 讀出來的不同:列檔或抽樣規則跟 data/nmnist.py 對不上")
    if np.any(np.diff(time_us) < 0):
        raise RuntimeError("N-MNIST 事件的 µs 時間有遞減")
    return [event_word(int(a), int(b), int(c), int(d)) for a, b, c, d in zip(x, y, polarity, time_us)]


def write_case(out_dir: Path, name: str, cycles_per_us: int, words: list[int]) -> str:
    """寫一個情境檔,回傳檔名。"""
    if not 1 <= cycles_per_us <= 255:
        raise ValueError(f"{name}: k={cycles_per_us} 不在 1~255")
    if not 1 <= len(words) <= 2 ** 11 - 1:
        raise ValueError(f"{name}: N={len(words)} 不在 1~2047")
    times = [word & (2 ** TIME_WIDTH - 1) for word in words]
    if any(later < earlier for earlier, later in zip(times, times[1:])):
        raise ValueError(f"{name}: 時間有遞減")
    file_name = f"event_player_{name}.txt"
    lines = [f"cycles_per_us {cycles_per_us}", f"count {len(words)}"] + [f"event {word:016x}" for word in words]
    (out_dir / file_name).write_text("\n".join(lines) + "\n")
    return file_name


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--training-repo", required=True, type=Path, help="訓練端(Spiking-Affine-Lazy-Training)的根目錄")
    parser.add_argument("--out-dir", required=True, type=Path, help="sim_1/new/board/ref")
    args = parser.parse_args()
    salt_runner.setup_salt(args.training_repo)

    rng = np.random.default_rng(SEED)
    cases = [
        ("example_k2", 2, hand_case_words(rng, [10, 14, 14])),
        ("same_time_k3", 3, hand_case_words(rng, [500] * 6)),
        ("single_k255", 255, hand_case_words(rng, [7])),
        ("gaps_k255", 255, hand_case_words(rng, [3, 4, 4, 5, 300, 301, 20000])),
        ("large_time_k1", 1, hand_case_words(rng, [2 ** 33 + 5, 2 ** 33 + 6, 2 ** 33 + 6, 2 ** 33 + 40,
                                                  2 ** 33 + 1000])),
    ]
    words = nmnist_words(args.training_repo)
    cases += [("nmnist_k125", 125, words), ("nmnist_k1", 1, words)]

    args.out_dir.mkdir(parents=True, exist_ok=True)
    file_names = [write_case(args.out_dir, name, cycles_per_us, case_words) for name, cycles_per_us, case_words in cases]
    (args.out_dir / CASES_FILE).write_text("\n".join(file_names) + "\n")
    print(f"{len(file_names)} 個情境寫到 {args.out_dir}")


if __name__ == "__main__":
    main()
