"""產生上板比對(SaltBoard 的 net_test)跟整串模擬(tb_board_chain_*,清單見 run_tb_board_chain.tcl)的答案檔、情境清單,
串通 PS-PL Part 5 接網路上板比對 spec 第 7 項。

答案從整條網路的答案檔抽出來,不重算:
    salt_conv_fc_net_SAT0.txt(繞回)、salt_conv_fc_net_SAT1.txt(飽和),scripts/net/gen_salt_conv_fc_net_ref.py 產生,
    裡面每筆樣本的 fc_update 行就是網路每一次更新的 t 跟 n_out 顆 V̂,照 update_done 的順序。
輸入檔用串通 PS-PL Part 2 傳輸上板 產生的 10 筆(gen_board_transfer_input.py 寫到 --cases-dir),不另外產生:
    第 0 筆 event_player_nmnist_k125.txt(Part 1 的情境檔複本),第 i 筆 event_player_nmnist<i>_k125.txt,i = 1~9。

寫檔前檢查,不成立就停:
    整條網路答案檔第 i 筆的 in 行(網路的輸入)等於輸入檔第 i 筆換算的 (x, y, 極性, floor(t_us / 1000)),筆數相同:
        確認是同一筆、同一批事件,輸入檔的事件字欄位照 EvtDecoder 的排法(位元 56~46 x、45~35 y、34 極性、33~0 t)。
    每筆樣本最後一次更新的 t 大於第 floor(N/2) - 1 筆事件的 t:net_test --inject count 只送前 floor(N/2) 筆,
        時間不倒退,所以最後一次更新是後半段的事件造成的,少送一半時更新次數一定變少,反向測試才抓得到。

寫到 --cases-dir 的東西:
    net_answer_<wrap|saturate>_<i>.txt:第 i 筆樣本的答案,格式照輸入檔的寫法
        neurons <n_out>
        count <m>
        update <t> <V̂_0> ... <V̂_{n_out-1}>   × m,十進位,第 n 行是編號 n 的那次更新
    net_cases_<wrap|saturate>.txt:一行一筆樣本「<輸入檔> <答案檔>」,路徑相對於清單所在的資料夾

用法(WSL,conda 環境 jax,在 scripts/board 目錄執行;先跑 gen_salt_conv_fc_net_ref.py、gen_board_transfer_input.py):
    python gen_board_net_answer.py \
        --net-ref-dir /mnt/d/Project/SALT/SALT-FPGA/SaltNET/SaltNET.srcs/sim_1/new/net/ref \
        --cases-dir /mnt/d/Project/SALT/SALT-FPGA/SaltBoard/software/cases
"""
import argparse
from dataclasses import dataclass, field
from pathlib import Path

# 版本短名字(跟 quant_versions.txt、合成腳本相同) → 整條網路答案檔的 SAT
VERSIONS = {"wrap": 0, "saturate": 1}
SAMPLE_COUNT = 10
INPUT_FILES = ["event_player_nmnist_k125.txt"] + [f"event_player_nmnist{i}_k125.txt" for i in range(1, SAMPLE_COUNT)]

# 事件字的欄位(EvtDecoder 的排法)
X_LSB = 46
Y_LSB = 35
POLARITY_BIT = 34
COORD_MASK = (1 << 11) - 1
TIME_US_MASK = (1 << 34) - 1
US_PER_MS = 1000


@dataclass
class NetSample:
    """整條網路答案檔裡的一筆樣本:網路的輸入 (x, y, c, t),每一次更新 (t, V̂...)。"""
    inputs: list[tuple[int, int, int, int]] = field(default_factory=list)
    updates: list[tuple[int, ...]] = field(default_factory=list)


def read_net_reference(path: Path) -> list[NetSample]:
    """只讀 sample、in、fc_update 行;sample 行的第 1 個數是 in 的筆數,用來確認沒漏讀。"""
    samples: list[NetSample] = []
    expected_inputs: list[int] = []
    with path.open() as reference:
        for line in reference:
            kind, _, rest = line.partition(" ")
            if kind == "sample":
                samples.append(NetSample())
                expected_inputs.append(int(rest.split()[0]))
            elif kind == "in":
                samples[-1].inputs.append(tuple(int(value) for value in rest.split()))
            elif kind == "fc_update":
                samples[-1].updates.append(tuple(int(value) for value in rest.split()))
    for index, (sample, count) in enumerate(zip(samples, expected_inputs)):
        if len(sample.inputs) != count:
            raise RuntimeError(f"{path} 第 {index} 筆:sample 行寫 {count} 筆輸入,讀到 {len(sample.inputs)} 行 in")
    return samples


def read_input_events(path: Path) -> list[tuple[int, int, int, int]]:
    """輸入檔的事件拆成 (x, y, 極性, t_us)。"""
    lines = path.read_text().split("\n")
    kind, cycles_per_us = lines[0].split()
    if kind != "cycles_per_us":
        raise RuntimeError(f"{path}:第 1 行不是 cycles_per_us")
    kind, count = lines[1].split()
    if kind != "count":
        raise RuntimeError(f"{path}:第 2 行不是 count")
    events = []
    for line in lines[2:2 + int(count)]:
        kind, word_hex = line.split()
        if kind != "event":
            raise RuntimeError(f"{path}:{line!r} 不是 event 行")
        word = int(word_hex, 16)
        events.append(((word >> X_LSB) & COORD_MASK, (word >> Y_LSB) & COORD_MASK, (word >> POLARITY_BIT) & 1,
                       word & TIME_US_MASK))
    if len(events) != int(count):
        raise RuntimeError(f"{path}:count 寫 {count},只有 {len(events)} 個 event")
    return events


def check_sample(name: str, events: list[tuple[int, int, int, int]], sample: NetSample) -> None:
    """輸入檔跟整條網路答案的輸入是同一批事件;後半段的事件有造成更新(--inject count 的前提)。"""
    converted = [(x, y, c, t_us // US_PER_MS) for x, y, c, t_us in events]
    if converted != sample.inputs:
        mismatch = next((i for i, (a, b) in enumerate(zip(converted, sample.inputs)) if a != b),
                        min(len(converted), len(sample.inputs)))
        raise RuntimeError(f"{name}:輸入檔換算後跟整條網路答案的 in 行從第 {mismatch} 筆開始不同"
                           f"({len(converted)} 筆 / {len(sample.inputs)} 筆)")
    if not sample.updates:
        raise RuntimeError(f"{name}:一次更新都沒有,--inject count 的前提不成立")
    half_last_time = converted[len(converted) // 2 - 1][3]
    if sample.updates[-1][0] <= half_last_time:
        raise RuntimeError(f"{name}:最後一次更新 t={sample.updates[-1][0]} 不大於第 {len(converted) // 2 - 1} 筆事件的"
                           f" t={half_last_time},只送前一半時更新次數可能不變,--inject count 抓不到")


def write_answer(path: Path, updates: list[tuple[int, ...]]) -> None:
    neuron_counts = {len(update) - 1 for update in updates}
    if len(neuron_counts) != 1:
        raise RuntimeError(f"{path.name}:每一次更新的 V̂ 個數不一樣:{sorted(neuron_counts)}")
    lines = [f"neurons {neuron_counts.pop()}", f"count {len(updates)}"]
    lines += ["update " + " ".join(str(value) for value in update) for update in updates]
    path.write_text("\n".join(lines) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--net-ref-dir", required=True, type=Path,
                        help="整條網路答案檔所在的 sim_1/new/net/ref")
    parser.add_argument("--cases-dir", required=True, type=Path,
                        help="SaltBoard/software/cases:讀輸入檔,寫答案檔、清單")
    args = parser.parse_args()

    input_events = [read_input_events(args.cases_dir / name) for name in INPUT_FILES]
    for version, saturate in VERSIONS.items():
        samples = read_net_reference(args.net_ref_dir / f"salt_conv_fc_net_SAT{saturate}.txt")
        if len(samples) < SAMPLE_COUNT:
            raise RuntimeError(f"salt_conv_fc_net_SAT{saturate}.txt 只有 {len(samples)} 筆樣本,要 {SAMPLE_COUNT} 筆")
        case_lines = []
        for index, (input_name, events) in enumerate(zip(INPUT_FILES, input_events)):
            answer_name = f"net_answer_{version}_{index}.txt"
            check_sample(f"{version} 第 {index} 筆({input_name})", events, samples[index])
            write_answer(args.cases_dir / answer_name, samples[index].updates)
            case_lines.append(f"{input_name} {answer_name}")
            print(f"{version} 第 {index} 筆:{len(events)} 個事件,{len(samples[index].updates)} 次更新")
        (args.cases_dir / f"net_cases_{version}.txt").write_text("\n".join(case_lines) + "\n")
    print(f"答案檔、清單寫到 {args.cases_dir}")


if __name__ == "__main__":
    main()
