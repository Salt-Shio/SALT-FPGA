"""產生上板傳輸測試(SaltBoard 的 transfer_test)的情境檔,串通 PS-PL Part 2 傳輸上板 spec 的驗證段。

傳輸測試收回來的事件應該跟寫進輸入 BRAM 的相同,情境檔本身就是答案,不另外產生答案檔。
情境檔的格式跟 gen_event_player_mem.py(Part 1 播放器)相同:
    cycles_per_us <k>
    count <N>
    event <16 位十六進位>   × N

寫進 --out-dir 的東西:
    Part 1 的 7 個情境檔:從 --part1-dir(sim_1/new/board/ref)照它的情境清單原樣複製,上板跟模擬讀同一份
    event_player_nmnist<i>_k125.txt,i = 1~9:N-MNIST test 用 seed 0 抽的第 i 筆,前 2000 個事件,k = 125
        (第 0 筆就是 Part 1 的 nmnist_k125;串通 PS-PL Part 5 接網路上板比對 用同一批 10 筆)
        寫檔前跟 Part 1 一樣確認 floor(t_us / 1000) 跟 x、y、c 都等於訓練端 load_split 讀出來的
    event_player_full_random_k1.txt:N = 2047,k = 1,64 位元每一位都有 0 有 1
        輸入 BRAM 用到最後一格、GPIO 裡 N 的 11 個位元全是 1
        位元 63~34 隨機。時間是 [2^33 - 3000, 2^33 + 3000) 裡的隨機值、排序:跨過 2^33,
        位元 33~0 每一位都有 0 有 1,而且整段只有 6000 µs(k = 1 時 6000 拍)
    board_transfer_cases.txt:一行一個情境檔名,transfer_test 照這個順序跑

用法(WSL,conda 環境 jax,在 scripts/board 目錄執行):
    python gen_board_transfer_input.py \
        --training-repo /mnt/d/Project/SALT/Spiking-Affine-Lazy-Training \
        --part1-dir /mnt/d/Project/SALT/SALT-FPGA/SaltNET/SaltNET.srcs/sim_1/new/board/ref \
        --out-dir /mnt/d/Project/SALT/SALT-FPGA/SaltBoard/software/cases
"""
import argparse
import shutil
from pathlib import Path

import numpy as np

import gen_event_player_mem as part1   # 情境檔格式、讀 N-MNIST 原始檔;它也負責把 scripts/、scripts/conv 加進 sys.path
import salt_runner                     # noqa: E402

SEED = 1                     # full_random 的亂數種子(Part 1 的手寫情境用 0)
NMNIST_SAMPLES = range(1, 10)
NMNIST_CYCLES_PER_US = 125
FULL_COUNT = 2 ** 11 - 1     # N 的 11 個位元全是 1,也是輸入 BRAM 最後一格
FULL_CYCLES_PER_US = 1
FULL_TIME_CENTER = 2 ** 33   # 時間跨過這裡,位元 33~0 每一位都翻到
FULL_TIME_HALF_SPAN = 3000
EVENT_WIDTH = 64
CASES_FILE = "board_transfer_cases.txt"


def full_random_words(rng: np.random.Generator) -> list[int]:
    """N = 2047 筆,位元 63~34 隨機,時間排序後跨過 2^33;回傳前確認 64 位元每一位都有 0 有 1。"""
    times = np.sort(rng.integers(FULL_TIME_CENTER - FULL_TIME_HALF_SPAN, FULL_TIME_CENTER + FULL_TIME_HALF_SPAN,
                                 size=FULL_COUNT, dtype=np.int64))
    high_bits = rng.integers(0, 2 ** (EVENT_WIDTH - part1.TIME_WIDTH), size=FULL_COUNT, dtype=np.int64)
    words = [(int(high) << part1.TIME_WIDTH) | int(time) for high, time in zip(high_bits, times)]
    ones = 0
    zeros = 0
    for word in words:
        ones |= word
        zeros |= ~word & (2 ** EVENT_WIDTH - 1)
    if ones != 2 ** EVENT_WIDTH - 1 or zeros != 2 ** EVENT_WIDTH - 1:
        raise RuntimeError(f"full_random 沒有每一位都翻到:一直是 0 的 {~ones & (2 ** EVENT_WIDTH - 1):016x},"
                           f"一直是 1 的 {~zeros & (2 ** EVENT_WIDTH - 1):016x}")
    return words


def copy_part1_cases(part1_dir: Path, out_dir: Path) -> list[str]:
    """照 Part 1 的情境清單把情境檔原樣複製過來,回傳檔名。"""
    names = (part1_dir / part1.CASES_FILE).read_text().split()
    if not names:
        raise RuntimeError(f"{part1_dir / part1.CASES_FILE} 是空的")
    for name in names:
        shutil.copyfile(part1_dir / name, out_dir / name)
    return names


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--training-repo", required=True, type=Path, help="訓練端(Spiking-Affine-Lazy-Training)的根目錄")
    parser.add_argument("--part1-dir", required=True, type=Path, help="Part 1 情境檔所在的 sim_1/new/board/ref")
    parser.add_argument("--out-dir", required=True, type=Path, help="SaltBoard/software/cases")
    args = parser.parse_args()
    salt_runner.setup_salt(args.training_repo)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    file_names = copy_part1_cases(args.part1_dir, args.out_dir)
    for sample_index in NMNIST_SAMPLES:
        words = part1.nmnist_words(args.training_repo, sample_index)
        file_names.append(part1.write_case(args.out_dir, f"nmnist{sample_index}_k{NMNIST_CYCLES_PER_US}",
                                           NMNIST_CYCLES_PER_US, words))
    file_names.append(part1.write_case(args.out_dir, f"full_random_k{FULL_CYCLES_PER_US}", FULL_CYCLES_PER_US,
                                       full_random_words(np.random.default_rng(SEED))))

    (args.out_dir / CASES_FILE).write_text("\n".join(file_names) + "\n")
    print(f"{len(file_names)} 個情境寫到 {args.out_dir}")


if __name__ == "__main__":
    main()
