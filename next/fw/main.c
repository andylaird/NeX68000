// X68000 for the Next: disk controller firmware (docs/x68000-next-disks.md).
// Finds the disk images chosen in the KS3 firmware's picker on the SD card (FAT16/FAT32; fragmented images up to 32 pieces),
// mounts them in the core's disk slots, lets the 68000 start, then serves its sector reads and writes.
#include <stdint.h>

// ---------------------------------------------------------------------------------------------- hardware
#define IO(off)     (*(volatile uint32_t *)(0x8000 + (off)))
#define SPI_DATA    IO(0x00)
#define SPI_CTRL    IO(0x04)
#define BLK_CTRL    IO(0x08)
#define BLK_ADDR    IO(0x0C)
#define DISK_REQ    IO(0x10)
#define DISK_LBA    IO(0x14)
#define DISK_ACK    IO(0x18)
#define DISK_MOUNT  IO(0x1C)
#define DISK_SIZE   IO(0x20)
#define DISK_SIZEH  IO(0x24)
#define AUX_ADDR    IO(0x28)
#define AUX_DATA    IO(0x2C)
#define AUX_CMD     IO(0x30)
#define SYS         IO(0x34)
#define TIME_US     IO(0x38)
#define DEBUG       IO(0x3C)        // progress / error code for the board's debug screen (see mount_all)
#define BLK_CRC     IO(0x40)        // CRC-16 of the last block received
#define RETRIES     IO(0x44)        // sector reads repeated after a CRC error (debug screen)
#define OSD_CTRL    IO(0x48)        // w: bit 0 overlay on; r: bit 0 on, bit 1 menu asked for (cleared by reading)
#define MENU_KEY    IO(0x4C)        // r: bit 31 a Next key pressed (cleared by reading), bits 5-0 its number
#define JOY         IO(0x50)        // r: pad 1 (15-0), pad 2 (31-16): 0 up 1 down 2 left 3 right 4 A 5 B 6 C 7 START
#define SRAM_CTRL   IO(0x54)        // w: bit 0 load the battery SRAM, bit 1 save it; r: bit 0 the 68000 wrote it
#define OPTIONS     IO(0x58)        // bit 0: HDMI with audio (1) or plain DVI (0); bit 1: the MIDI board present;
                                    // bit 2: CPU turbo (the 68000 at 20 MHz)
#define OPT_HDMI    1u
#define OPT_MIDI    2u
#define OPT_TURBO   4u
#define OSD         ((volatile uint8_t *)0xC000)   // the overlay: characters 000-1FF (32 x 16), font 200-7FF

#define CS_ON   1u
#define FAST    2u
#define BLK_CARD_TO_RAM  0u
#define BLK_CARD_TO_CORE 1u
#define BLK_CORE_TO_CARD 2u

// the KS3 firmware's names and config block (core.cfg): pages 248 and 249, SRAM words 1F0000 and 1F2000
#define CFG_WORD    0x1F0000u
#define NAMES_WORD  0x1F2000u
#define LIST_WORD   0x1F4000u       // page 250: the disk menu's file list, 16 bytes ("NAME.EXT") per file
#define CG_WORD     0x180000u       // the CG ROM (F00000); its 8 x 16 font is at F3A800

// the drives served: core slot, picker (userfile line) index, folder under the core's directory, name offset, the
// image extensions the drive takes (one or two, 3 characters each). The KS3 firmware's file selector lists every file
// in the folder, so a chosen file of another type is refused, and the drive stays empty.
struct drive { uint8_t slot, picker; char dir[12]; uint8_t name_off; char ext[7]; };
static const struct drive drives[] = {
    { 0, 0, "FDD        ",  0, "XDFDIM" },   // FDD0
    { 1, 1, "FDD        ", 16, "XDFDIM" },   // FDD1
    { 4, 2, "HDD        ", 32, "HDS" },      // SxSI hard disk 1
    { 2, 3, "HDD        ", 48, "HDF" },      // SASI hard disk: the XDF path's SASI target 0; the IPL boots it itself
};
#define NDRIVES (sizeof drives / sizeof drives[0])
#define SRAM_DRV    NDRIVES         // the battery SRAM: /MACHINES/<dir>/SRAM.DAT (16 KB) in the core's slot 3

// Each image as up to MAXEXT extents (runs of consecutive clusters): image sector img on is card sector card on,
// up to the next extent's img. A fragmented image is followed once, at mount; serving needs no FAT work.
// Up to 16 extents for each floppy, 32 for each hard disk, 4 for the battery SRAM's image, from one pool.
struct ext { uint32_t img, card; };
static struct ext exts[16 + 16 + 32 + 32 + 4];
static uint8_t  n_ext[NDRIVES + 1];
static const uint8_t ext_base[NDRIVES + 1] = { 0, 16, 32, 64, 96 };
static const uint8_t ext_max[NDRIVES + 1]  = { 16, 16, 32, 32, 4 };
#define EXT_BASE(d) (ext_base[d])
#define EXT_MAX(d)  (ext_max[d])
static int8_t   slot_drive[8] = { -1, -1, -1, -1, -1, -1, -1, -1 };
static uint32_t img_sectors[8];
static uint8_t  sector[512] __attribute__((aligned(4)));
static uint8_t  sdhc;
static uint8_t  spi_mode;           // SPI_CTRL bits other than chip select

// ---------------------------------------------------------------------------------------------- small helpers
static void *memset_(void *d, int c, uint32_t n) { uint8_t *p = d; while (n--) *p++ = (uint8_t)c; return d; }
void *memset(void *d, int c, unsigned n) { return memset_(d, c, n); }
void *memcpy(void *d, const void *s, unsigned n) { uint8_t *p = d; const uint8_t *q = s; while (n--) *p++ = *q++; return d; }
static uint32_t le16(const uint8_t *p) { return p[0] | (uint32_t)p[1] << 8; }
static uint32_t le32(const uint8_t *p) { return le16(p) | le16(p + 2) << 16; }
static void wait_us(uint32_t us) { uint32_t t = TIME_US; while (TIME_US - t < us) ; }

static void sram_write(uint32_t word, uint16_t v)
{
    AUX_ADDR = word;
    AUX_DATA = v;
    AUX_CMD = 1;
    while (AUX_CMD & 1) ;
}
static uint16_t sram_read(uint32_t word)
{
    AUX_ADDR = word;
    AUX_CMD = 0;
    while (AUX_CMD & 1) ;
    return (uint16_t)AUX_DATA;
}
// byte i of a block the KS3 firmware wrote at a SRAM word (little-endian: byte 2n in the low half of word n)
static uint8_t sram_byte(uint32_t word, uint32_t i)
{
    uint16_t w = sram_read(word + (i >> 1));
    return (i & 1) ? (uint8_t)(w >> 8) : (uint8_t)w;
}

// ---------------------------------------------------------------------------------------------- SD card (SPI)
static uint8_t spi(uint8_t b)
{
    SPI_DATA = b;
    while (SPI_CTRL & 0x100) ;
    return (uint8_t)SPI_DATA;
}
static void cs(int on) { SPI_CTRL = spi_mode | (on ? CS_ON : 0); }

static uint8_t sd_cmd(uint8_t cmd, uint32_t arg, uint8_t crc)
{
    spi(0xFF);
    spi(0x40 | cmd);
    spi(arg >> 24); spi(arg >> 16); spi(arg >> 8); spi(arg);
    spi(crc);
    uint8_t r = 0xFF;
    for (int i = 0; i < 10 && (r & 0x80); i++) r = spi(0xFF);
    return r;
}
static int sd_init(void)
{
    spi_mode = 0;
    cs(0);
    for (int i = 0; i < 10; i++) spi(0xFF);           // 80 clocks with the card deselected
    cs(1);
    if (sd_cmd(0, 0, 0x95) != 0x01) { cs(0); return -1; }
    int v2 = 0;
    if (sd_cmd(8, 0x1AA, 0x87) == 0x01) {              // SD v2: check the echo
        uint8_t r[4];
        for (int i = 0; i < 4; i++) r[i] = spi(0xFF);
        if (r[2] != 0x01 || r[3] != 0xAA) { cs(0); return -2; }
        v2 = 1;
    }
    uint32_t t0 = TIME_US;
    for (;;) {                                         // ACMD41 until ready (up to 1 s)
        sd_cmd(55, 0, 0x65);
        if (sd_cmd(41, v2 ? 0x40000000u : 0, 0x77) == 0) break;
        if (TIME_US - t0 > 1000000) { cs(0); return -3; }
    }
    sdhc = 0;
    if (v2 && sd_cmd(58, 0, 0xFD) == 0) {              // OCR: CCS = block addressing
        uint8_t ocr0 = spi(0xFF);
        spi(0xFF); spi(0xFF); spi(0xFF);
        sdhc = (ocr0 & 0x40) != 0;
    }
    if (!sdhc) sd_cmd(16, 512, 0xFF);
    cs(0);
    spi_mode = FAST;
    cs(0);
    return 0;
}
static int wait_token(void)
{
    uint32_t t0 = TIME_US;
    uint8_t r;
    while ((r = spi(0xFF)) == 0xFF) if (TIME_US - t0 > 200000) return -1;
    return r == 0xFE ? 0 : -1;
}
// read a card sector: into sector[] (BLK_CARD_TO_RAM) or into the core's buffer (BLK_CARD_TO_CORE)
static uint32_t retries;
static int sd_read1(uint32_t lba, uint32_t mode)
{
    cs(1);
    int ok = sd_cmd(17, sdhc ? lba : lba << 9, 0xFF) == 0 && wait_token() == 0;
    if (ok) {
        BLK_ADDR = (uint32_t)sector;
        BLK_CTRL = mode;
        while (BLK_CTRL & 1) ;
        uint32_t crc = spi(0xFF) << 8;
        crc |= spi(0xFF);
        ok = crc == BLK_CRC;                           // the data arrived as the card sent it
    }
    cs(0);
    spi(0xFF);
    return ok ? 0 : -1;
}
// read a card sector into the RAM's sector buffer or the core's disk buffer; up to 4 tries
static int sd_read(uint32_t lba, uint32_t mode)
{
    for (int i = 0; i < 4; i++) {
        if (sd_read1(lba, mode) == 0) return 0;
        RETRIES = ++retries;
    }
    return -1;
}
// write a card sector from the core's buffer
static int sd_write_core(uint32_t lba)
{
    cs(1);
    int ok = sd_cmd(24, sdhc ? lba : lba << 9, 0xFF) == 0;
    if (ok) {
        spi(0xFF);
        spi(0xFE);
        BLK_CTRL = BLK_CORE_TO_CARD;
        while (BLK_CTRL & 1) ;
        spi(0xFF); spi(0xFF);                          // CRC (not checked in SPI mode)
        ok = (spi(0xFF) & 0x1F) == 0x05;               // data accepted
        uint32_t t0 = TIME_US;
        while (spi(0xFF) == 0x00) if (TIME_US - t0 > 500000) { ok = 0; break; }   // busy
    }
    cs(0);
    spi(0xFF);
    return ok ? 0 : -1;
}

// ---------------------------------------------------------------------------------------------- FAT16 / FAT32
static uint32_t fat_start, data_start, root_start, root_sectors, root_clus;
static uint8_t  spc, fat32;
static uint32_t cached = 0xFFFFFFFFu;

static int read_cached(uint32_t lba)
{
    if (lba == cached) return 0;
    cached = 0xFFFFFFFFu;
    if (sd_read(lba, BLK_CARD_TO_RAM)) return -1;
    cached = lba;
    return 0;
}
static int fat_mount(void)
{
    uint32_t vol = 0;
    if (read_cached(0)) return -1;
    if (le16(sector + 510) != 0xAA55) return -2;
    if (!((sector[0] == 0xEB || sector[0] == 0xE9) && le16(sector + 11) == 512)) {
        vol = le32(sector + 446 + 8);                  // MBR: the first partition
        if (read_cached(vol)) return -1;
    }
    if (le16(sector + 11) != 512) return -3;
    spc = sector[13];
    uint32_t rsvd = le16(sector + 14), nfats = sector[16], rootents = le16(sector + 17);
    uint32_t fatsz = le16(sector + 22);
    fat32 = fatsz == 0;
    if (fat32) { fatsz = le32(sector + 36); root_clus = le32(sector + 44); }
    fat_start = vol + rsvd;
    root_start = fat_start + nfats * fatsz;
    root_sectors = (rootents * 32 + 511) / 512;
    data_start = root_start + root_sectors;
    return 0;
}
static uint32_t clus_sector(uint32_t c) { return data_start + (c - 2) * spc; }
static uint32_t fat_next(uint32_t c)
{
    uint32_t off = fat32 ? c * 4 : c * 2;
    if (read_cached(fat_start + (off >> 9))) return 0xFFFFFFFFu;
    if (fat32) { uint32_t n = le32(sector + (off & 511)) & 0x0FFFFFFFu; return n >= 0x0FFFFFF8u ? 0xFFFFFFFFu : n; }
    uint32_t n = le16(sector + (off & 511));
    return n >= 0xFFF8u ? 0xFFFFFFFFu : n;
}
// find an 11-character 8.3 name in a directory (cluster 0: the FAT16 root); returns 0 and fills clus/size if found.
// name11 = 0: list the directory's .XDF / .DIM files into the SRAM (LIST_WORD) instead, nfiles of them.
static uint32_t nfiles;
static void list_add(const uint8_t *d)
{
    if (nfiles == 256 || (d[11] & 0x10)) return;      // full, or a folder
    if (!((d[8] == 'X' && d[9] == 'D' && d[10] == 'F') || (d[8] == 'D' && d[9] == 'I' && d[10] == 'M'))) return;
    char n[16];
    int j = 0;
    for (int i = 0; i < 8 && d[i] != ' '; i++) n[j++] = (char)d[i];
    n[j++] = '.';
    for (int i = 8; i < 11 && d[i] != ' '; i++) n[j++] = (char)d[i];
    while (j < 16) n[j++] = 0;
    for (int i = 0; i < 8; i++) sram_write(LIST_WORD + nfiles * 8 + i, (uint8_t)n[2 * i] | (uint8_t)n[2 * i + 1] << 8);
    nfiles++;
}
static int dir_find(uint32_t dclus, const char *name11, uint32_t *clus, uint32_t *size)
{
    uint32_t c = dclus, s = 0;
    for (;;) {
        uint32_t lba;
        if (c == 0) { if (s >= root_sectors) return -1; lba = root_start + s; }
        else lba = clus_sector(c) + s;
        if (read_cached(lba)) return -1;
        for (int e = 0; e < 512; e += 32) {
            uint8_t *d = sector + e;
            if (d[0] == 0) return -1;                  // end of directory
            if (d[0] == 0xE5 || (d[11] & 0x0F) == 0x0F || (d[11] & 0x08)) continue;   // deleted, LFN, label
            if (!name11) { list_add(d); continue; }
            int i = 0;
            while (i < 11 && d[i] == (uint8_t)name11[i]) i++;
            if (i == 11) {
                *clus = le16(d + 26) | (fat32 ? le16(d + 20) << 16 : 0);
                *size = le32(d + 28);
                return 0;
            }
        }
        s++;
        if (c != 0 && s == spc) { s = 0; c = fat_next(c); if (c == 0xFFFFFFFFu || c < 2) return -1; }
    }
}
// "NAME.EXT" (or a path component without a dot) -> "NAME    EXT"
static void to83(const char *s, char *n11)
{
    int i = 0;
    for (int k = 0; k < 11; k++) n11[k] = ' ';
    while (*s && *s != '.' && *s != '/' && i < 8) { char c = *s++; n11[i++] = (c >= 'a' && c <= 'z') ? c - 32 : c; }
    while (*s && *s != '.' && *s != '/') s++;
    if (*s == '.') {
        s++; i = 8;
        while (*s && *s != '/' && i < 11) { char c = *s++; n11[i++] = (c >= 'a' && c <= 'z') ? c - 32 : c; }
    }
}

// ---------------------------------------------------------------------------------------------- mounting
static char core_path[32];

// returns the number of extents (into ex, at most max), or -1 not found, -2 more fragments, -3 cluster chain too short
// the cluster of the core's folder /MACHINES/<dir>/, or of its subfolder sub (an 11-character name, e.g. FDD);
// 0 if not found
static uint32_t core_dir(const char *sub)
{
    char n11[11];
    uint32_t c = fat32 ? root_clus : 0, sz;
    // the core's folder, "/MACHINES/<dir>/", component by component
    const char *p = core_path;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        to83(p, n11);
        if (dir_find(c, n11, &c, &sz)) return 0;
        while (*p && *p != '/') p++;
    }
    if (sub && dir_find(c, sub, &c, &sz)) return 0;
    return c;
}
// fname ("NAME.EXT") in the folder at cluster c
static int find_image(uint32_t c, const char *fname, uint32_t *size, struct ext *ex, int max)
{
    char n11[11];
    if (!c) return -1;
    to83(fname, n11);
    uint32_t first;
    if (dir_find(c, n11, &first, size) || first < 2) return -1;
    // follow the cluster chain, one extent per run of consecutive clusters
    uint32_t csh = 9;                                   // log2 of the cluster size (a power of two): no division
    while ((1u << csh) < spc * 512u) csh++;
    uint32_t clusters = (*size + (1u << csh) - 1) >> csh;
    int n = 0;
    uint32_t cur = first, run = first, k_run = 0;
    for (uint32_t k = 1; k <= clusters; k++) {
        uint32_t nx = k < clusters ? fat_next(cur) : 0;
        if (k < clusters && nx == cur + 1) { cur = nx; continue; }
        if (n == max) return -2;
        ex[n].img  = k_run * spc;
        ex[n].card = clus_sector(run);
        n++;
        if (k < clusters) {
            if (nx < 2 || nx == 0xFFFFFFFFu) return -3;
            run = cur = nx;
            k_run = k;
        }
    }
    return n;
}
// the card sector holding sector lba of drive d's image
static uint32_t card_sector(int d, uint32_t lba)
{
    const struct ext *e = exts + EXT_BASE(d);
    int i = n_ext[d] - 1;
    while (i > 0 && e[i].img > lba) i--;
    return e[i].card + (lba - e[i].img);
}

// MiSTer's way: the size on the shared bus while the slot's mount line is high (size 0: ejected)
static void mount_pulse(uint32_t slot, uint32_t size)
{
    DISK_SIZEH = 0;
    DISK_SIZE = size;
    DISK_MOUNT = 1u << slot;
    wait_us(100000);
    DISK_MOUNT = 0;
    wait_us(1000);
}
static char cur_name[2][13];        // the floppies' images, for the menu
// fname ("NAME.EXT") has one of drive dv's extensions (either case)
static int ext_ok(const struct drive *dv, const char *fname)
{
    const char *e = fname;
    while (*e && *e != '.') e++;
    if (!*e++) return 0;
    for (int k = 0; k < 6 && dv->ext[k]; k += 3) {
        int i = 0;
        while (i < 3 && (e[i] & ~0x20) == dv->ext[k + i]) i++;
        if (i == 3 && !e[3]) return 1;
    }
    return 0;
}
// mount fname ("NAME.EXT") in drive d; returns find_image's result (> 0 mounted), or -4 not an image for this drive
static int mount_drive(unsigned d, const char *fname)
{
    const struct drive *dv = &drives[d];
    if (!ext_ok(dv, fname)) return -4;
    uint32_t size;
    int r = find_image(core_dir(dv->dir), fname, &size, exts + EXT_BASE(d), EXT_MAX(d));
    if (r <= 0) return r;
    n_ext[d] = (uint8_t)r;
    slot_drive[dv->slot] = (int8_t)d;
    img_sectors[dv->slot] = (size + 511) >> 9;           // rounded up: a DIM ends in a half sector (256-byte header)
    if (d < 2) memcpy(cur_name[d], fname, 13);
    mount_pulse(dv->slot, size);
    return r;
}
static void eject_drive(unsigned d)
{
    img_sectors[drives[d].slot] = 0;
    cur_name[d][0] = 0;
    mount_pulse(drives[d].slot, 0);
}

// The battery SRAM: its image on the card (SRAM.DAT, 16 KB, the X68000's bytes ED0000-ED3FFF in order) is mounted
// in slot 3 and loaded into the core before the drives are mounted (an SxSI disk's driver is put into the SRAM when
// its drive is mounted) and before the 68000 starts; it is saved back 2 s after the 68000 last wrote its SRAM.
static uint8_t  sram_ok;
static uint32_t sram_reads;
static void serve_one(void);
static void sram_load(void)
{
    uint32_t size;
    int r = find_image(core_dir(0), "SRAM.DAT", &size, exts + EXT_BASE(SRAM_DRV), EXT_MAX(SRAM_DRV));
    if (r <= 0 || size != 16384) return;
    n_ext[SRAM_DRV] = (uint8_t)r;
    slot_drive[3] = SRAM_DRV;
    img_sectors[3] = 32;
    mount_pulse(3, size);
    sram_reads = 0;
    SRAM_CTRL = 1;                                      // the core reads its 32 sectors through slot 3
    uint32_t t0 = TIME_US;
    while (sram_reads < 32 && TIME_US - t0 < 2000000) serve_one();
    sram_ok = sram_reads == 32;
}

// The options (OPTIONS; the disk menu's OPTIONS page changes them while running):
//   HDMI with audio, or plain DVI (picture only; a DVI monitor shows HDMI's audio packets as noise). The display's
//   EDID can't be read on this board, so: core.cfg's "hdmi=dvi" or "hdmi=hdmi", else the Next's own HDMISound setting
//   (CONFIG.INI hdmisound, the KS3 firmware's config block +6: 1 yes, 0 no).
//   The MIDI board (MIDI out on the expansion connector's A15): off unless core.cfg says "midi=on".
//   CPU turbo (the 68000 at 20 MHz instead of 10): off unless core.cfg says "turbo=on".
// The KS3 firmware ignores these lines.
static uint32_t opts;
static int match(const char *ln, const char *w)
{
    while (*w) if (*ln++ != *w++) return 0;
    return 1;
}
static void options_setup(void)
{
    opts = sram_byte(CFG_WORD, 6) ? OPT_HDMI : 0;
    char n11[11];
    uint32_t c = core_dir(0), first, size;
    to83("CORE.CFG", n11);
    if (c && !dir_find(c, n11, &first, &size) && first >= 2) {
        // core.cfg's first cluster (it is a few hundred bytes), line by line: the first 9 characters of each line
        char ln[10];
        uint32_t col = 0, n = size < spc * 512u ? size : spc * 512u;
        for (uint32_t i = 0; i <= n; i++) {
            char ch = '\n';
            if (i < n) {
                if (!(i & 511) && read_cached(clus_sector(first) + (i >> 9))) break;
                ch = (char)sector[i & 511];
            }
            if (ch == '\n' || ch == '\r') {
                ln[col] = 0;
                if (match(ln, "hdmi=dvi")) opts &= ~OPT_HDMI;
                if (match(ln, "hdmi=hdmi")) opts |= OPT_HDMI;
                if (match(ln, "midi=on")) opts |= OPT_MIDI;
                if (match(ln, "midi=off")) opts &= ~OPT_MIDI;
                if (match(ln, "turbo=on")) opts |= OPT_TURBO;
                if (match(ln, "turbo=off")) opts &= ~OPT_TURBO;
                col = 0;
            } else if (col < 9) ln[col++] = (ch >= 'A' && ch <= 'Z') ? ch + 32 : ch;
        }
    }
    OPTIONS = opts;
}

// DEBUG codes: 10 started, 20 config found, 30 SD card ready, 40 FAT mounted;
// E0 no config block, E1-E3 SD init (no CMD0 reply, CMD8 echo, ACMD41 timeout), E4-E6 FAT (read, signature, sector);
// at the end: 1 0 f n mmmm (80-BF): f an image was refused (more fragments than its extents, or its cluster chain
// ends early), n a chosen file was not found or is not an image for its drive (its extension), mmmm the drives
// mounted (bit 0 FDD0, 1 FDD1, 2 SxSI, 3 SASI)
static void mount_all(void)
{
    DEBUG = 0x10;
    // the KS3 firmware's config block: +16 which pickers chose a file, +32 the core's path
    for (int i = 0; i < 31; i++) {
        core_path[i] = (char)sram_byte(CFG_WORD, 32 + i);
        if (!core_path[i]) break;
    }
    core_path[31] = 0;
    if (core_path[0] != '/') { DEBUG = 0xE0; return; }  // no config block: started without the KS3 firmware
    DEBUG = 0x20;
    int e = sd_init();
    if (e) { DEBUG = 0xE0 - e; return; }
    DEBUG = 0x30;
    e = fat_mount();
    if (e) { DEBUG = 0xE3 - e; return; }
    DEBUG = 0x40;
    options_setup();
    sram_load();
    uint32_t mounted = 0, frag = 0, missing = 0;
    for (unsigned d = 0; d < NDRIVES; d++) {
        const struct drive *dv = &drives[d];
        if (!sram_byte(CFG_WORD, 16 + dv->picker)) continue;
        char fname[13];
        for (int i = 0; i < 12; i++) fname[i] = (char)sram_byte(NAMES_WORD, dv->name_off + i);
        fname[12] = 0;
        int r = mount_drive(d, fname);
        if (r == -2 || r == -3) frag = 1;
        else if (r <= 0) missing = 1;
        if (r > 0) mounted |= 1u << d;
    }
    DEBUG = 0x80 | frag << 5 | missing << 4 | mounted;
    // Consume the selection: SRAM keeps its contents while the Next is powered, and the KS3 firmware doesn't clear
    // the picker results when every picker is skipped, so a later start would mount the old choice again.
    for (uint32_t w = 8; w < 16; w++) sram_write(CFG_WORD + w, 0);       // config +16..31: the "chosen" flags
    for (uint32_t w = 0; w < 8 * NDRIVES; w++) sram_write(NAMES_WORD + w, 0);   // the names (16 bytes each)
}

// ---------------------------------------------------------------------------------------------- serving
static void serve_one(void)
{
    {
        uint32_t req = DISK_REQ;
        if (!req) return;
        int wr = (req & 0xFF) == 0;
        int slot = 0;                                   // the lowest request (a loop: __builtin_ctz brings a table)
        for (uint32_t m = wr ? req >> 8 : req; !(m & 1); m >>= 1) slot++;
        uint32_t bit = 1u << slot;
        uint32_t lba = DISK_LBA;
        DISK_ACK = bit;
        // the core drops its request once it sees the acknowledge
        uint32_t t0 = TIME_US;
        while ((DISK_REQ & (wr ? bit << 8 : bit)) && TIME_US - t0 < 1000) ;
        if (img_sectors[slot] && lba < img_sectors[slot]) {
            uint32_t cs_ = card_sector(slot_drive[slot], lba);
            if (slot == 3 && !wr) sram_reads++;
            if (wr) sd_write_core(cs_);
            else    sd_read(cs_, BLK_CARD_TO_CORE);
        }
        DISK_ACK = 0;
    }
}

// ---------------------------------------------------------------------------------------------- the disk menu
// The DRIVE button or EXTEND + SYMBOL + D: a list of the FDD folder's images over the picture, for drive 0 or 1, and
// the options page (HDMI sound, MIDI out).
// Next keys: UP / DOWN move, LEFT / RIGHT a page, SPACE drive 0 / drive 1 / options, ENTER insert (or change an
// option), BREAK close. Pads: up / down, left / right a page, C drive 0 / 1 / options, A insert / change, B close.
#define K_ENTER 30
#define K_SPACE 35
#define K_UP    41
#define K_BREAK 46
#define K_RIGHT 53
#define K_LEFT  54
#define K_DOWN  55
#define ROWS    9                    // list rows on screen (5-13)
static uint8_t font_done;

static void osd_put(int row, int col, const char *s, int inv)
{
    volatile uint8_t *o = OSD + row * 32;
    while (*s && col < 32) o[col++] = (uint8_t)*s++ | (inv ? 0x80 : 0);
}
static void osd_row(int row, const char *s, int inv)
{
    volatile uint8_t *o = OSD + row * 32;
    for (int c = 0; c < 32; c++) o[c] = inv ? 0xA0 : 0x20;
    osd_put(row, 1, s, inv);
}
static void list_name(int e, char *n)
{
    for (int k = 0; k < 12; k++) n[k] = (char)sram_byte(LIST_WORD + (e - 1) * 8, k);
    n[12] = 0;
}
static void menu_draw(unsigned drv, int cur, int top)
{
    osd_row(0, "FLOPPY DISKS", 1);
    for (unsigned d = 0; d < 3; d++) {
        osd_row(2 + d, d == 2 ? "  OPTIONS" : d ? "  DRIVE 1" : "  DRIVE 0", d == drv);
        if (d < 2) osd_put(2 + d, 12, cur_name[d][0] ? cur_name[d] : "(empty)", d == drv);
        if (d == drv) osd_put(2 + d, 1, ">", 1);
    }
    if (drv == 2) {
        for (int i = 0; i < ROWS; i++) osd_row(5 + i, "", 0);
        osd_put(6, 3, "HDMI SOUND", cur == 0);
        osd_put(6, 16, (opts & OPT_HDMI) ? "ON " : "OFF", cur == 0);
        osd_put(7, 3, "MIDI OUT", cur == 1);
        osd_put(7, 16, (opts & OPT_MIDI) ? "ON " : "OFF", cur == 1);
        osd_put(8, 3, "CPU TURBO", cur == 2);
        osd_put(8, 16, (opts & OPT_TURBO) ? "ON " : "OFF", cur == 2);
        osd_put(10, 3, "HDMI SOUND OFF FOR A DVI", 0);
        osd_put(11, 3, "MONITOR. MIDI: RESET AFTER", 0);
        osd_put(12, 3, "CHANGING IT. TURBO: 20 MHZ,", 0);
        osd_put(13, 3, "SOME GAMES RUN TOO FAST.", 0);
        osd_row(14, "ENTER change   SPACE drive", 0);
        osd_row(15, "BREAK close", 0);
        return;
    }
    for (int i = 0; i < ROWS; i++) {
        int e = top + i;                                // entry 0: eject, then the files
        char n[13];
        if (e == 0) memcpy(n, "(eject)", 8);
        else if ((uint32_t)e <= nfiles) list_name(e, n);
        else n[0] = 0;
        osd_row(5 + i, "", 0);
        osd_put(5 + i, 3, n, e == cur);
    }
    osd_row(14, "ENTER insert   SPACE drive", 0);
    osd_row(15, "BREAK close", 0);
}
static void menu(void)
{
    if (!font_done) {
        // the X68000's 8 x 16 font, codes 20-7F, from the CG ROM (loaded as dumped: the even byte in a word's low half)
        for (uint32_t i = 0; i < 96 * 8; i++) {
            uint16_t w = sram_read(CG_WORD + 0x3A800 / 2 + 0x20 * 8 + i);
            OSD[0x200 + 2 * i] = (uint8_t)w;
            OSD[0x201 + 2 * i] = (uint8_t)(w >> 8);
        }
        nfiles = 0;
        uint32_t c = core_dir(drives[0].dir);
        uint32_t cl, sz;
        if (c) dir_find(c, 0, &cl, &sz);
        font_done = 1;
    }
    unsigned drv = 0;
    int cur = 0, top = 0, last = (int)nfiles;
    uint32_t joy_q = 0xFFFFFFFFu, t_rep = 0;
    menu_draw(drv, cur, top);
    OSD_CTRL = 1;
    for (;;) {
        serve_one();
        if (OSD_CTRL & 2) break;                        // asked for again: close
        int act = -1;
        uint32_t k = MENU_KEY;
        if (k & 0x80000000u) act = (int)(k & 63);
        // the pads, both ports: act on a new press; up / down / left / right repeat after 0.4 s, every 0.12 s
        uint32_t j = JOY, jj = (j | j >> 16) & 0xFF, jq = (joy_q | joy_q >> 16) & 0xFF;
        uint32_t now = TIME_US;
        if (jj & ~jq) t_rep = now + 400000;
        else if ((jj & 15) && (int32_t)(now - t_rep) >= 0) { jq = 0; t_rep = now + 120000; }
        joy_q = j;
        uint32_t jn = jj & ~jq;
        if (jn & 1) act = K_UP;
        if (jn & 2) act = K_DOWN;
        if (jn & 4) act = K_LEFT;
        if (jn & 8) act = K_RIGHT;
        if (jn & 0x40) act = K_SPACE;
        if (jn & 0x10) act = K_ENTER;
        if (jn & 0x20) act = K_BREAK;
        if (act < 0) continue;
        if (act == K_BREAK) break;
        if (act == K_ENTER && drv == 2) {               // the options: change the one under the cursor
            opts ^= 1u << cur;                          // the rows in bit order: HDMI, MIDI, turbo
            OPTIONS = opts;
            menu_draw(drv, cur, top);
            continue;
        }
        if (act == K_ENTER) {
            if (cur == 0) eject_drive(drv);
            else {
                char n[13];
                list_name(cur, n);
                if (mount_drive(drv, n) <= 0) { osd_row(14, "CAN'T USE THAT IMAGE", 1); continue; }
            }
            break;
        }
        if (act == K_SPACE) { drv = drv == 2 ? 0 : drv + 1; if (drv == 2 || cur > last) cur = top = 0; }
        if (act == K_UP && cur > 0) cur--;
        if (act == K_DOWN && cur < (drv == 2 ? 2 : last)) cur++;
        if (act == K_LEFT && drv < 2) cur = cur > ROWS ? cur - ROWS : 0;
        if (act == K_RIGHT && drv < 2) cur = cur + ROWS < last ? cur + ROWS : last;
        if (cur < top) top = cur;
        if (cur >= top + ROWS) top = cur - ROWS + 1;
        menu_draw(drv, cur, top);
    }
    OSD_CTRL = 0;
}

int main(void)
{
    mount_all();
    SYS = 1;                                            // let the 68000 start
    uint32_t sram_dirty = 0, t_dirty = 0;
    for (;;) {
        serve_one();
        if (OSD_CTRL & 2) menu();                       // the DRIVE button or EXTEND + SYMBOL + D
        if (sram_ok) {
            if (SRAM_CTRL & 1) { sram_dirty = 1; t_dirty = TIME_US; }        // the 68000 wrote its SRAM
            else if (sram_dirty && TIME_US - t_dirty > 2000000) {             // quiet for 2 s: save it
                sram_dirty = 0;
                SRAM_CTRL = 2;                          // the core writes its 32 sectors through slot 3
            }
        }
    }
    return 0;
}
