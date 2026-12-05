# Supported cameras

Shutterlink picks a profile from what the camera reports, not from a model
list: every Canon EOS body gets the Canon profile and every Nikon body gets
the Nikon profile. This page lists the popular interchangeable-lens bodies
announced since 2007 that the profiles are meant to serve.

**Only the Canon EOS R has been tried on real hardware.** Everything else
is built from the public PTP specification and libgphoto2's notes and is
tested against a fake camera. Please report what works and what doesn't.

- **Canon profile:** lists JPEG and RAW (CR3, CR2), follows new shots
  through the EOS event queue, reads the clock. Wi-Fi works only on bodies
  with "Remote control (EOS Utility)"; older ones need a USB cable.
- **Nikon profile:** lists JPEG and NEF, follows new shots through the Nikon
  GetEvent operation when the body offers it, and otherwise notices them by
  re-scanning. USB is expected to work but has never been tried. Wi-Fi is not
  supported: discovery and pairing are Canon-only.
- **Limits for RAW other than CR3:** NEF and CR2 files are listed, downloaded,
  uploaded and saved, but a RAW-only shot has no full-size preview (the
  thumbnail is shown instead) and isn't shared through Live Share. RAW+JPEG
  pairs work normally. HEIF and TIFF files are hidden.
- **Any Canon or Nikon** gets its vendor profile, including fixed-lens
  models; only other makers fall back to generic PTP (JPEG only).

**Skipped on purpose:** fixed-lens cameras, the Nikon 1 system, Canon cinema
bodies, bodies announced in 2006 or earlier, and obscure variants.

## Canon

### DSLR

- EOS 5D Mark II (2008)
- EOS 5D Mark III (2012)
- EOS 5D Mark IV (2016)
- EOS 5DS (2015)
- EOS 5DS R (2015)
- EOS 6D (2012)
- EOS 6D Mark II (2017)
- EOS 7D (2009)
- EOS 7D Mark II (2014)
- EOS 70D (2013)
- EOS 77D (2017)
- EOS 80D (2015)
- EOS 90D (2019)
- EOS 60D (2010)
- EOS 50D (2008)
- EOS 40D (2007)
- EOS 1D Mark III (2007)
- EOS 1Ds Mark III (2007)
- EOS 1D Mark IV (2009)
- EOS 1D X (2011)
- EOS 1D X Mark II (2016)
- EOS 1D X Mark III (2020)
- EOS 450D (Rebel XSi) (2008)
- EOS 500D (Rebel T1i) (2009)
- EOS 550D (Rebel T2i) (2010)
- EOS 600D (Rebel T3i) (2011)
- EOS 650D (Rebel T4i) (2012)
- EOS 700D (Rebel T5i) (2013)
- EOS 750D (Rebel T6i) (2015)
- EOS 760D (Rebel T6s) (2015)
- EOS 800D (Rebel T7i) (2017)
- EOS 850D (Rebel T8i) (2020)
- EOS 1000D (Rebel XS) (2008)
- EOS 1100D (Rebel T3) (2011)
- EOS 1200D (Rebel T5) (2014)
- EOS 1300D (Rebel T6) (2016)
- EOS 2000D (Rebel T7) (2018)
- EOS 4000D (Rebel T100) (2018)
- EOS 100D (Rebel SL1) (2013)
- EOS 200D (Rebel SL2) (2017)
- EOS 250D (Rebel SL3) (2019)

### Mirrorless

- EOS M (2012)
- EOS M2 (2013)
- EOS M3 (2015)
- EOS M5 (2016)
- EOS M6 (2017)
- EOS M6 Mark II (2019)
- EOS M10 (2015)
- EOS M50 (2018)
- EOS M50 Mark II (2020)
- EOS M100 (2017)
- EOS M200 (2019)
- EOS R (2018)
- EOS RP (2019)
- EOS R5 (2020)
- EOS R6 (2020)
- EOS R3 (2021)
- EOS R7 (2022)
- EOS R10 (2022)
- EOS R6 Mark II (2022)
- EOS R8 (2023)
- EOS R50 (2023)
- EOS R100 (2023)
- EOS R5 Mark II (2024)
- EOS R1 (2024)

## Nikon

### DSLR

- D40X (2007)
- D60 (2008)
- D90 (2008)
- D300 (2007)
- D300S (2009)
- D700 (2008)
- D3 (2007)
- D3S (2009)
- D3X (2008)
- D3000 (2009)
- D3100 (2010)
- D3200 (2012)
- D3300 (2014)
- D3400 (2016)
- D3500 (2018)
- D5000 (2009)
- D5100 (2011)
- D5200 (2012)
- D5300 (2013)
- D5500 (2015)
- D5600 (2016)
- D7000 (2010)
- D7100 (2013)
- D7200 (2015)
- D7500 (2017)
- D600 (2012)
- D610 (2013)
- D750 (2014)
- D800 (2012)
- D800E (2012)
- D810 (2014)
- D850 (2017)
- Df (2013)
- D500 (2016)
- D780 (2020)
- D4 (2012)
- D4S (2014)
- D5 (2016)
- D6 (2020)

### Mirrorless

- Z 6 (2018)
- Z 7 (2018)
- Z 5 (2020)
- Z 6II (2020)
- Z 7II (2020)
- Z 50 (2019)
- Z fc (2021)
- Z 30 (2022)
- Z 9 (2021)
- Z 8 (2023)
- Z f (2023)
- Z 6III (2024)
- Z 50II (2024)
- Z 5II (2025)
