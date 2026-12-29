import subprocess
import os
import time
import sys
import signal


scripts = ['quic_server.py', 'vio_server.py']


def kill_existing_script(script_name):
    """Kill any existing instance of the script across Linux distros/containers"""
    try:
        subprocess.run(['pkill', '-f', script_name], stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    except OSError:
        pass  # procps is not installed


def run_script(script_name):
    kill_existing_script(script_name)
    time.sleep(0.5)
    p = subprocess.Popen([sys.executable, script_name])
    return p


processes = []


def signal_handler(sig, frame):
    print('\nShutting down GFK server...')
    for p in processes:
        try:
            p.terminate()
            p.wait(timeout=3)
        except Exception:
            try:
                p.kill()
            except Exception:
                pass
    sys.exit(0)


if __name__ == "__main__":
    os.chdir(os.path.dirname(os.path.abspath(__file__)))
    signal.signal(signal.SIGINT, signal_handler)
    if hasattr(signal, 'SIGTERM'):
        signal.signal(signal.SIGTERM, signal_handler)

    print("Starting GFK server...")
    p1 = run_script(scripts[0])
    time.sleep(1)
    p2 = run_script(scripts[1])
    processes.extend([p1, p2])

    print("GFK server running. Press Ctrl+C to stop.\n")

    try:
        while True:
            time.sleep(2)
            for i, p in enumerate(processes):
                if p.poll() is not None:
                    print(f"{scripts[i]} exited ({p.returncode}). Restarting...", flush=True)
                    processes[i] = subprocess.Popen([sys.executable, scripts[i]])
    except KeyboardInterrupt:
        signal_handler(None, None)
