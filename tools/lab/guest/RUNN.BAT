@echo off
echo WINDOWS KERNELS > ALLRES.TXT
call ONE NBENCH RUN RESULT
call ONE SUPERPI RUN RESULT
echo ===== finished >> ALLRES.TXT
