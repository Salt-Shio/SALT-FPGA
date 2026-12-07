"""量化模型檔匯出成 SaltNET RTL 用 $readmemh 讀的 .mem 檔:一層三個檔,權重、門檻、衰減表。

吃 salt 的量化模型檔(用 salt 的存讀讀)跟硬體參數 n_col(FC 每列幾顆神經元,一個記憶體位址存一整列)。
每層的權重位元數、門檻寬度(暫存器寬度)、衰減碼寬度(f_a)、整層一個門檻(per_tensor)都在量化模型檔裡,
n_col 是唯一要另外給的。.mem 一行放什麼見 fpga_export.py 檔頭列的規格。

用法(WSL,conda 環境 jax,在 scripts 目錄執行):
    python export_mem.py <量化模型檔> --out-dir <輸出目錄> \
        --training-repo /mnt/d/Project/SALT/Spiking-Affine-Lazy-Training [--fc-cols <n_col>]
輸出:<輸出目錄>/<層名>_weight.mem、<層名>_threshold.mem、<層名>_decay.mem,不 fire 的 FC 層沒有門檻檔。
.mem 放 SaltNET.srcs/sources_1/mem/<量化資料夾>/。換 n_col 要重新匯出。
"""
import argparse
import sys
from pathlib import Path

import numpy as np

from fpga_export import (conv_weight_lines, decay_lines, fc_threshold_lines, fc_weight_lines, threshold_lines,
                         write_mem)


def conv_layer_lines(*, weight_codes: np.ndarray, in_channels: int, kernel_size: int, weight_bits: int,
                     v_th: np.ndarray | None, register_bits: int, shared_threshold: bool,
                     decay_table: np.ndarray, f_a: int) -> dict[str, list[str]]:
    """一層 conv 的三種檔的每一行:{"weight" | "threshold" | "decay": 行}。

    v_th: (OC,) 整數門檻。shared_threshold 是 True(權重 per_tensor)時門檻檔只有整層一個門檻一行,
    False 時逐 output channel 一行。門檻寬度 register_bits,衰減碼寬度 f_a。
    v_th 是 None(這層不 fire)時 raise ValueError:conv 層要能 fire。其餘檢查見 fpga_export 的各函式。
    """
    if v_th is None:
        raise ValueError("conv 層沒有門檻,要能 fire")
    thresholds = np.asarray(v_th)[:1] if shared_threshold else v_th
    return {"weight": conv_weight_lines(weight_codes, in_channels, kernel_size, weight_bits),
            "threshold": threshold_lines(thresholds, register_bits),
            "decay": decay_lines(decay_table, f_a)}


def fc_layer_lines(*, weight_codes: np.ndarray, weight_bits: int, v_th: np.ndarray | None, register_bits: int,
                   shared_threshold: bool, decay_table: np.ndarray, f_a: int, n_col: int) -> dict[str, list[str]]:
    """一層 FC 的檔的每一行:{"weight" | "threshold" | "decay": 行},這層不 fire(v_th 是 None)時沒有 "threshold"。

    權重照 n_col 接成寬字。v_th: (n_out,) 整數門檻:shared_threshold 是 True(權重 per_tensor)時只有整層一個門檻
    一行,False 時照 n_col 接成寬字。門檻寬度 register_bits,衰減碼寬度 f_a。檢查見 fpga_export 的各函式。
    """
    contents = {"weight": fc_weight_lines(weight_codes, weight_bits, n_col)}
    if v_th is not None:
        contents["threshold"] = (threshold_lines(np.asarray(v_th)[:1], register_bits) if shared_threshold
                                 else fc_threshold_lines(v_th, register_bits, n_col))
    contents["decay"] = decay_lines(decay_table, f_a)
    return contents


def export(quant_model_path: Path, out_dir: Path, fc_cols: int | None) -> dict[str, dict[str, Path]]:
    """量化模型檔的每一層寫進 out_dir,回傳 {層名: {種類: 路徑}}。需要先把訓練端放進 sys.path。

    有 conv、FC 以外的層、或網路有 FC 層但 fc_cols 是 None 時 raise ValueError。
    每一層的內容都算完、檢查過才建資料夾寫檔,出錯時不留任何檔。
    """
    from salt.layers.conv import ConvLayer
    from salt.layers.fc import FCLayer
    from salt.saving import load_quant_model

    model = load_quant_model(quant_model_path)
    contents = {}
    for name, layer in zip(model.network.names, model.network.layers):
        params = model.params[name]
        common = dict(weight_codes=params.weight_codes, weight_bits=params.spec.weight_bits, v_th=params.v_th,
                      register_bits=params.register_bits, shared_threshold=params.spec.granularity == "per_tensor",
                      decay_table=params.decay_table, f_a=params.spec.f_a)
        if isinstance(layer, ConvLayer):
            contents[name] = conv_layer_lines(in_channels=layer.input_shape[0], kernel_size=layer.config.kernel,
                                              **common)
        elif isinstance(layer, FCLayer):
            if fc_cols is None:
                raise ValueError(f"網路有 FC 層 {name},要用 --fc-cols 給 n_col")
            contents[name] = fc_layer_lines(n_col=fc_cols, **common)
        else:
            raise ValueError(f"{name} 是 {type(layer).__name__},只匯出 conv、FC")
    out_dir.mkdir(parents=True, exist_ok=True)
    paths = {}
    for name, files in contents.items():
        paths[name] = {kind: out_dir / f"{name}_{kind}.mem" for kind in files}
        for kind, lines in files.items():
            write_mem(paths[name][kind], lines)
    return paths


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("quant_model", type=Path, help="量化模型檔")
    parser.add_argument("--out-dir", required=True, type=Path, help="輸出目錄,不存在會建立")
    parser.add_argument("--training-repo", required=True, type=Path, help="訓練端(Spiking-Affine-Lazy-Training)的根目錄")
    parser.add_argument("--fc-cols", type=int, default=None,
                        help="FC 層每列幾顆神經元 n_col,所有 FC 層共用,網路有 FC 層時必填")
    args = parser.parse_args()
    sys.path.insert(0, str(args.training_repo))
    for name, files in export(args.quant_model, args.out_dir, args.fc_cols).items():
        print(f"{name}:" + "、".join(str(path) for path in files.values()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
