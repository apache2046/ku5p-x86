"""udpmon.py <n> <s>: retries and errors of the network disk, disk activity, interrupts"""
import re, subprocess, sys, time
for i in range(int(sys.argv[1])):
    o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--xray'], capture_output=True, text=True).stdout
    g = lambda p: (re.search(p, o) or [None, '?'])[1]
    print(time.strftime('%H:%M:%S'), 'retry', g(r'udp_retry=(\d+)'), 'crc', g(r'udp_crc_err=(\d+)'), 'bad_seq', g(r'udp_bad_seq=(\d+)'), 'rx', g(r'udp_rx=(\d+)'), 'tx', g(r'udp_tx=(\d+)'), 'busy', g(r'busy=(\d)'), 'rd/wr', g(r'blk_rd=(\d)'), g(r'blk_wr=(\d)'), 'irqs', g(r'last4_irqs=(\[.*?\])'), 'pc', g(r'ret_PC=(\w+)'), flush=True); time.sleep(float(sys.argv[2]))
