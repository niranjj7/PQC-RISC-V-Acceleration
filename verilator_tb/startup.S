.section .text
.global _start
_start:
  la sp, _stack_top
  call main
1:
  j 1b          /* halt cleanly after main (no execution of garbage) */
.section .bss
.space 4096
_stack_top:
