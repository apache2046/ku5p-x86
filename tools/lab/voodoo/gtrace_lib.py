"""gtrace_lib.py: the record functions are in voodoo/trace/gtrace_info.py (one copy); here only the raw log of the logging Glide"""
import sys
import numpy as np
import labpath
sys.path.insert(0, labpath.LAB + '/voodoo/trace')
from gtrace_info import *
def raw(f): a = np.fromfile(f, dtype='<u4'); return a[:len(a) // 2 * 2].reshape(-1, 2)
