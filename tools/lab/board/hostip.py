"""hostip.py: this computer's address on the network that leads to the board (switch or direct cable)"""
import socket
BOARD = '10.10.23.246'


def hostip(board=BOARD):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect((board, 9)); a = s.getsockname()[0]; s.close(); return a          # (nothing is sent)


if __name__ == '__main__': print(hostip())
