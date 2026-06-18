.section .text
.global _start
_start:
  /* The TB drops the first instruction fetched after reset deassert, so the
     first 32-bit slot is sacrificial. Two c.nops fill it harmlessly before the
     real stack-pointer init, which must survive intact. */
  nop
  nop
  li sp, 0x0001FFF0      /* stack near top of 128 KiB TB memory, grows down */
  call main
1:
  j 1b                   /* halt cleanly after main */
