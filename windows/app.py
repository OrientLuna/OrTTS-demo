"""python -m windows.app --library path\\to\\ortts.dll"""
import argparse
from pathlib import Path
import sys
import tkinter as tk

from desktop.app import App
from windows.audio import StreamPlayer


def main():
    parser = argparse.ArgumentParser(description="OrTTS Windows 桌面 Demo")
    parser.add_argument("--library", type=Path, help="原生 ortts.dll")
    parser.add_argument("--state-dir", type=Path, help="独立用户数据目录")
    parser.add_argument("--audio-device", type=int, help="可选 WinMM waveOut 设备索引；默认系统映射器")
    args = parser.parse_args()
    if sys.platform != "win32":
        parser.error("windows.app 只能在 Windows 上运行")
    root = tk.Tk()
    app = App(root, args.library, args.state_dir, stream_player=StreamPlayer(args.audio_device))
    root.mainloop()


if __name__ == "__main__":
    main()
