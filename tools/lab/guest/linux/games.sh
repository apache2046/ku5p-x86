#!/bin/bash
# games and players from source in the Debian 9 toolchain (chroot /w/bpd), for i686 without SSE; result: /w/out/games.tar (/usr/local)
# games.sh [name ...]   names: sdl alsa mixer doom quake openttd supertux mpg123 tyrian
mountpoint -q /w/bpd/dev || mount --bind /dev /w/bpd/dev          # (without it /dev/null is a file, and tests of compiler options go wrong)
mkdir -p /w/bpd/src/dl /w/bpd/src/log /w/out
cp -u /host/dl/*.tar.gz /host/dl/*.zip /w/bpd/src/dl/ 2>/dev/null
# the libraries that the image has, for linking
L=/w/bpd/usr/lib/i386-linux-gnu; for l in libSDL-1.2.so.0 libSDL_image-1.2.so.0 libasound.so.2; do cp -L /w/root/usr/lib/i386-linux-gnu/$l $L/; done
ln -sf libSDL-1.2.so.0 $L/libSDL.so; ln -sf libSDL-1.2.so.0 $L/libSDL-1.2.so; ln -sf libSDL_image-1.2.so.0 $L/libSDL_image.so; ln -sf libasound.so.2 $L/libasound.so
rm -rf /w/bpd/src/shim; cp -r /host/shim /w/bpd/src/shim; cp /host/openttd.diff /w/bpd/src/
cat > /w/bpd/src/g.sh <<'EOF'
export CFLAGS="-O2 -march=i686 -mtune=pentium2 -fomit-frame-pointer" CXXFLAGS="-O2 -march=i686 -mtune=pentium2 -fomit-frame-pointer"
export LDFLAGS="-Wl,--unresolved-symbols=ignore-in-shared-libs" PATH=/opt/s/bin:$PATH PKG_CONFIG_PATH=/opt/s/lib/pkgconfig
D=/src/kout_games; mkdir -p /opt/s/share/aclocal $D; tar xzf /src/dl/sdl12.tar.gz -O --wildcards '*/sdl.m4' > /opt/s/share/aclocal/sdl.m4; export ACLOCAL_PATH=/opt/s/share/aclocal
un() { rm -rf /src/$1; mkdir -p /src/$1; tar xzf /src/dl/$1.tar.gz -C /src/$1 --strip-components=1; cd /src/$1; }
sdl() { un sdl12; ./configure --prefix=/opt/s --disable-shared --disable-nasm --disable-alsa --disable-pulseaudio && make install-hdrs install-bin
  sed -i "s|^libdir=.*|libdir=/usr/lib/i386-linux-gnu|; s|-L\${libdir}.*-lSDL.*|-lSDL -lpthread|" /opt/s/bin/sdl-config; cat /opt/s/bin/sdl-config | grep -A3 -e '--libs)'; sdl-config --cflags --libs; mkdir -p /opt/s/include/SDL
  tar xzf /src/dl/sdl12image.tar.gz -C /opt/s/include/SDL --strip-components=1 --wildcards '*/SDL_image.h'; ls /opt/s/include/SDL | wc -l; }
alsa() { un alsalib; autoreconf -fi && ./configure --prefix=/opt/s --disable-python --disable-topology && make -C include install; ls /opt/s/include/alsa | wc -l; }
mixer() { un sdl12mixer; for l in libogg libvorbis; do ( cd external/$l; chmod +x configure; touch aclocal.m4 configure Makefile.in config.h.in 2>/dev/null; sh ./configure --prefix=/opt/s --disable-shared --with-ogg=/opt/s && make -j3 && make install ) || return 1; done
  ( cd external/libmikmod; sh ./configure --prefix=/opt/s --disable-shared --disable-dl --disable-alldrv && make -j3 && make install ) || return 1
  CPPFLAGS="-I/opt/s/include" LDFLAGS="$LDFLAGS -L/opt/s/lib" sh ./configure --prefix=/opt/s --disable-shared --disable-music-ogg-shared --disable-music-mod-shared --disable-music-flac --disable-music-mp3 --disable-music-fluidsynth-midi --disable-music-timidity-midi --disable-smpegtest --disable-sdltest \
  && make -j3 && make install; un sdl12net; sh ./configure --prefix=/opt/s --disable-shared --disable-gui --disable-sdltest && make -j3 && make install; ls -la /opt/s/lib; }
MIX="-L/opt/s/lib -lSDL_mixer -lvorbisfile -lvorbis -logg -lmikmod -lSDL_net -lSDL -lm -lpthread"
doom() { un chocodoom; sed -i 's/ioperm(port_base, 2, /ioperm(port_base, 4, /; s/ioperm(opl_port_base, 2, /ioperm(opl_port_base, 4, /' opl/opl_linux.c; grep -c ', 4, ' opl/opl_linux.c      # (an OPL3 has four ports; with two the program crashes)
  autoreconf -fi && CFLAGS="$CFLAGS -I/opt/s/include" LDFLAGS="$LDFLAGS -L/opt/s/lib" LIBS="-lvorbisfile -lvorbis -logg -lmikmod -lm" ./configure --prefix=/usr/local --bindir=/usr/local/bin --disable-sdltest --without-libsamplerate --without-libpng && make -j4 && make DESTDIR=$D install || return 1; ls -la $D/usr/local/bin; }
quake() { un tyrquake; sed -i 's/ Xxf86vm$//' Makefile; CFLAGS="$CFLAGS -I/src/shim" make -j3 bin/tyr-quake VID_TARGET=x11 IN_TARGET=x11 SND_TARGET=oss CD_TARGET=null USE_X86_ASM=Y QBASEDIR=/usr/share/games/quake V=1 && install -D -s bin/tyr-quake $D/usr/local/bin/tyr-quake || return 1; ls -la bin; }
openttd() { un openttd144; patch -p1 < /src/openttd.diff || return 1; CFLAGS="$CFLAGS -std=gnu++98 -fno-lifetime-dse -fno-delete-null-pointer-checks" CXXFLAGS="$CXXFLAGS -std=gnu++98" ./configure --prefix-dir=/usr/local --binary-dir=bin --data-dir=share/games/openttd --install-dir=$D --disable-strip --with-sse=0 --without-icu --without-liblzo2 --without-allegro --with-sdl=/opt/s/bin/sdl-config --enable-static=0 --without-libtimidity && make -j4 && make install || return 1; ls -la $D/usr/local/bin; }
supertux() { un supertux; ls; sh ./autogen.sh; CFLAGS="$CFLAGS -I/opt/s/include" CXXFLAGS="$CXXFLAGS -std=gnu++98 -fpermissive -I/opt/s/include -I/opt/s/include/SDL" LDFLAGS="$LDFLAGS -L/opt/s/lib" LIBS="-lSDL_mixer -lvorbisfile -lvorbis -logg -lmikmod -lSDL -lSDL_image -lz -lm" ./configure --build=i686-pc-linux-gnu --host=i586-pc-linux-gnu --prefix=/usr/local --disable-opengl --disable-sdltest && make -j4 || return 1
  install -D src/supertux $D/usr/local/bin/supertux; mkdir -p $D/usr/local/share/supertux; cp -r data/* $D/usr/local/share/supertux/; rm -f $D/usr/local/share/supertux/Makefile*; du -sh $D/usr/local/share/supertux        # ("make install" stops: a file is listed twice)
  ls -la $D/usr/local/bin; }
mpg123() { un mpg123; ls | head -50; [ -x configure ] || autoreconf -fi; CPPFLAGS="-I/opt/s/include" ./configure --prefix=/usr/local --with-default-audio=alsa --with-audio="alsa oss" --disable-shared --enable-static --disable-modules && make -j4 && make DESTDIR=$D install || return 1; ls -la $D/usr/local/bin; }
tyrian() { un opentyrian; ls; head -60 Makefile; }
for f in $*; do ( set -o pipefail; $f ) > /src/log/$f.log 2>&1; echo "$f: exit $? ($(tail -1 /src/log/$f.log | cut -c1-120))"; done
EOF
time chroot /w/bpd bash /src/g.sh ${*:-sdl alsa mixer doom quake openttd supertux mpg123}
find /w/bpd/src/kout_games -type f | head -30; tar cf /w/out/games.tar -C /w/bpd/src/kout_games .
mkdir -p /host/log; cp /w/bpd/src/log/*.log /host/log/
