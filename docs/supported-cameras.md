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

**Status** is `Works` only where someone has tried the body. Canon Wi-Fi
also needs "Remote control (EOS Utility)" on the body; without it, use USB.
Every body also handles JPEG, and RAW+JPEG pairs work normally.

**Skipped on purpose:** fixed-lens cameras, the Nikon 1 system, Canon cinema
bodies, bodies announced in 2006 or earlier, and obscure variants.

## Canon

### DSLR

| Camera | Announced | RAW | Status |
|---|---|---|---|
| EOS 5D Mark II | 2008 | CR2 | Not tried yet; likely to work |
| EOS 5D Mark III | 2012 | CR2 | Not tried yet; likely to work |
| EOS 5D Mark IV | 2016 | CR2 | Not tried yet; likely to work |
| EOS 5DS | 2015 | CR2 | Not tried yet; likely to work |
| EOS 5DS R | 2015 | CR2 | Not tried yet; likely to work |
| EOS 6D | 2012 | CR2 | Not tried yet; likely to work |
| EOS 6D Mark II | 2017 | CR2 | Not tried yet; likely to work |
| EOS 7D | 2009 | CR2 | Not tried yet; likely to work |
| EOS 7D Mark II | 2014 | CR2 | Not tried yet; likely to work |
| EOS 70D | 2013 | CR2 | Not tried yet; likely to work |
| EOS 77D | 2017 | CR2 | Not tried yet; likely to work |
| EOS 80D | 2015 | CR2 | Not tried yet; likely to work |
| EOS 90D | 2019 | CR3 | Not tried yet; likely to work |
| EOS 60D | 2010 | CR2 | Not tried yet; likely to work |
| EOS 50D | 2008 | CR2 | Not tried yet; likely to work |
| EOS 40D | 2007 | CR2 | Not tried yet; likely to work |
| EOS 1D Mark III | 2007 | CR2 | Not tried yet; likely to work |
| EOS 1Ds Mark III | 2007 | CR2 | Not tried yet; likely to work |
| EOS 1D Mark IV | 2009 | CR2 | Not tried yet; likely to work |
| EOS 1D X | 2011 | CR2 | Not tried yet; likely to work |
| EOS 1D X Mark II | 2016 | CR2 | Not tried yet; likely to work |
| EOS 1D X Mark III | 2020 | CR3 | Not tried yet; likely to work |
| EOS 450D (Rebel XSi) | 2008 | CR2 | Not tried yet; likely to work |
| EOS 500D (Rebel T1i) | 2009 | CR2 | Not tried yet; likely to work |
| EOS 550D (Rebel T2i) | 2010 | CR2 | Not tried yet; likely to work |
| EOS 600D (Rebel T3i) | 2011 | CR2 | Not tried yet; likely to work |
| EOS 650D (Rebel T4i) | 2012 | CR2 | Not tried yet; likely to work |
| EOS 700D (Rebel T5i) | 2013 | CR2 | Not tried yet; likely to work |
| EOS 750D (Rebel T6i) | 2015 | CR2 | Not tried yet; likely to work |
| EOS 760D (Rebel T6s) | 2015 | CR2 | Not tried yet; likely to work |
| EOS 800D (Rebel T7i) | 2017 | CR2 | Not tried yet; likely to work |
| EOS 850D (Rebel T8i) | 2020 | CR2 | Not tried yet; likely to work |
| EOS 1000D (Rebel XS) | 2008 | CR2 | Not tried yet; likely to work |
| EOS 1100D (Rebel T3) | 2011 | CR2 | Not tried yet; likely to work |
| EOS 1200D (Rebel T5) | 2014 | CR2 | Not tried yet; likely to work |
| EOS 1300D (Rebel T6) | 2016 | CR2 | Not tried yet; likely to work |
| EOS 2000D (Rebel T7) | 2018 | CR2 | Not tried yet; likely to work |
| EOS 4000D (Rebel T100) | 2018 | CR2 | Not tried yet; likely to work |
| EOS 100D (Rebel SL1) | 2013 | CR2 | Not tried yet; likely to work |
| EOS 200D (Rebel SL2) | 2017 | CR2 | Not tried yet; likely to work |
| EOS 250D (Rebel SL3) | 2019 | CR2 | Not tried yet; likely to work |

### Mirrorless

| Camera | Announced | RAW | Status |
|---|---|---|---|
| EOS M | 2012 | CR2 | Not tried yet; likely to work |
| EOS M2 | 2013 | CR2 | Not tried yet; likely to work |
| EOS M3 | 2015 | CR2 | Not tried yet; likely to work |
| EOS M5 | 2016 | CR2 | Not tried yet; likely to work |
| EOS M6 | 2017 | CR2 | Not tried yet; likely to work |
| EOS M6 Mark II | 2019 | CR3 | Not tried yet; likely to work |
| EOS M10 | 2015 | CR2 | Not tried yet; likely to work |
| EOS M50 | 2018 | CR3 | Not tried yet; likely to work |
| EOS M50 Mark II | 2020 | CR3 | Not tried yet; likely to work |
| EOS M100 | 2017 | CR2 | Not tried yet; likely to work |
| EOS M200 | 2019 | CR3 | Not tried yet; likely to work |
| EOS R | 2018 | CR3 | Works on Android, over Wi-Fi and USB |
| EOS RP | 2019 | CR3 | Not tried yet; likely to work |
| EOS R5 | 2020 | CR3 | Not tried yet; likely to work |
| EOS R6 | 2020 | CR3 | Not tried yet; likely to work |
| EOS R3 | 2021 | CR3 | Not tried yet; likely to work |
| EOS R7 | 2022 | CR3 | Not tried yet; likely to work |
| EOS R10 | 2022 | CR3 | Not tried yet; likely to work |
| EOS R6 Mark II | 2022 | CR3 | Not tried yet; likely to work |
| EOS R8 | 2023 | CR3 | Not tried yet; likely to work |
| EOS R50 | 2023 | CR3 | Not tried yet; likely to work |
| EOS R100 | 2023 | CR3 | Not tried yet; likely to work |
| EOS R5 Mark II | 2024 | CR3 | Not tried yet; likely to work |
| EOS R1 | 2024 | CR3 | Not tried yet; likely to work |

## Nikon

### DSLR

| Camera | Announced | RAW | Status |
|---|---|---|---|
| D40X | 2007 | NEF | Experimental, USB only; never tried |
| D60 | 2008 | NEF | Experimental, USB only; never tried |
| D90 | 2008 | NEF | Experimental, USB only; never tried |
| D300 | 2007 | NEF | Experimental, USB only; never tried |
| D300S | 2009 | NEF | Experimental, USB only; never tried |
| D700 | 2008 | NEF | Experimental, USB only; never tried |
| D3 | 2007 | NEF | Experimental, USB only; never tried |
| D3S | 2009 | NEF | Experimental, USB only; never tried |
| D3X | 2008 | NEF | Experimental, USB only; never tried |
| D3000 | 2009 | NEF | Experimental, USB only; never tried |
| D3100 | 2010 | NEF | Experimental, USB only; never tried |
| D3200 | 2012 | NEF | Experimental, USB only; never tried |
| D3300 | 2014 | NEF | Experimental, USB only; never tried |
| D3400 | 2016 | NEF | Experimental, USB only; never tried |
| D3500 | 2018 | NEF | Experimental, USB only; never tried |
| D5000 | 2009 | NEF | Experimental, USB only; never tried |
| D5100 | 2011 | NEF | Experimental, USB only; never tried |
| D5200 | 2012 | NEF | Experimental, USB only; never tried |
| D5300 | 2013 | NEF | Experimental, USB only; never tried |
| D5500 | 2015 | NEF | Experimental, USB only; never tried |
| D5600 | 2016 | NEF | Experimental, USB only; never tried |
| D7000 | 2010 | NEF | Experimental, USB only; never tried |
| D7100 | 2013 | NEF | Experimental, USB only; never tried |
| D7200 | 2015 | NEF | Experimental, USB only; never tried |
| D7500 | 2017 | NEF | Experimental, USB only; never tried |
| D600 | 2012 | NEF | Experimental, USB only; never tried |
| D610 | 2013 | NEF | Experimental, USB only; never tried |
| D750 | 2014 | NEF | Experimental, USB only; never tried |
| D800 | 2012 | NEF | Experimental, USB only; never tried |
| D800E | 2012 | NEF | Experimental, USB only; never tried |
| D810 | 2014 | NEF | Experimental, USB only; never tried |
| D850 | 2017 | NEF | Experimental, USB only; never tried |
| Df | 2013 | NEF | Experimental, USB only; never tried |
| D500 | 2016 | NEF | Experimental, USB only; never tried |
| D780 | 2020 | NEF | Experimental, USB only; never tried |
| D4 | 2012 | NEF | Experimental, USB only; never tried |
| D4S | 2014 | NEF | Experimental, USB only; never tried |
| D5 | 2016 | NEF | Experimental, USB only; never tried |
| D6 | 2020 | NEF | Experimental, USB only; never tried |

### Mirrorless

| Camera | Announced | RAW | Status |
|---|---|---|---|
| Z 6 | 2018 | NEF | Experimental, USB only; never tried |
| Z 7 | 2018 | NEF | Experimental, USB only; never tried |
| Z 5 | 2020 | NEF | Experimental, USB only; never tried |
| Z 6II | 2020 | NEF | Experimental, USB only; never tried |
| Z 7II | 2020 | NEF | Experimental, USB only; never tried |
| Z 50 | 2019 | NEF | Experimental, USB only; never tried |
| Z fc | 2021 | NEF | Experimental, USB only; never tried |
| Z 30 | 2022 | NEF | Experimental, USB only; never tried |
| Z 9 | 2021 | NEF | Experimental, USB only; never tried |
| Z 8 | 2023 | NEF | Experimental, USB only; never tried |
| Z f | 2023 | NEF | Experimental, USB only; never tried |
| Z 6III | 2024 | NEF | Experimental, USB only; never tried |
| Z 50II | 2024 | NEF | Experimental, USB only; never tried |
| Z 5II | 2025 | NEF | Experimental, USB only; never tried |
