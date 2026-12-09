# LinkedIn tolerates volume but not rhythm. An hour of evenly spaced runs at a
# 32 s median (2026-08-03, 91 runs) drew a data-scraping notice on the account.
# An hour at a 47 s median with 31 s minimum gaps (2026-07-22, 70 runs) passed.
# 35 s plus up to 30 s reproduces the hour that passed.
pacing {secs 35 jitter 30}
