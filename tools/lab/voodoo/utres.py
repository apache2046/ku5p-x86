"""utres.py: result lines and the lines about Glide in the log of Unreal Tournament on the running machine"""
import re, sys
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
from gfile import Guest
t = Guest().read('UT/SYSTEM/UNREALTOURNAMENT.LOG').decode('latin1').replace('\r', ''); print(len(t), 'bytes'); print('\n'.join(l for l in t.split('\n') if re.search(r'(?i)frames rendered|glide|3dfx|render|tmu|error|critical|CPU|detected|Exit|closed|warning', l))[:3500])
