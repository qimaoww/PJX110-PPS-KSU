// SPDX-License-Identifier: GPL-2.0-only
/*
 * pjx110_pps_runtime.c - Universal zero-flash, zero-reboot hot-switch PPS
 * (0 / 33W / 55W + Charge Boost) kernel module for OnePlus Ace 3 Pro
 * (PJX110 / corvette, ColorOS 15 / 16 / 17, Android 14 GKI 6.1.x).
 *
 * Architecture:
 *  - Uses only frozen Android 14 GKI 6.1 core symbol exports (17 identical CRCs
 *    across 6.1.75 / 6.1.118 / 6.1.141 / 6.1.157); resolves oplus_chg_v2
 *    symbols dynamically with strict kCFI hash verification.
 *  - Dynamically allocates collision-free phandles above the live device tree
 *    maximum and patches a static writable copy of the 55W FDT blob in RAM
 *    (cp_ic, dpdm_switch_ic, adsp_pps, virtual_pps) before unflattening.
 *  - Accepts verified per-firmware struct offsets via RO module parameters
 *    (defaulting to PJX110_16.0.2.400) and performs multi-point live memory
 *    fingerprinting on every struct before mutating a single byte.
 *  - Supports both ColorOS 15 (12-byte CPA entries, optional extra default
 *    mask, lockless virtual_cp) and ColorOS 16/17 (16-byte CPA entries,
 *    mutex-protected virtual_cp).
 *  - Exposes writable sysfs parameters (profile / pps_first / boost) for
 *    live zero-reboot hot-switching, refusing changes with -EBUSY while fast
 *    charging is active and preserving all stock hardware thermal/current caps.
 */
#include "activation_payload.h"

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef signed int s32;
typedef unsigned long size_t;
typedef unsigned long long u64;

#define NULL ((void *)0)
#define EBUSY  16
#define EINVAL 22
#define ENODEV 19

#define CHG_PROTOCOL_INVALID (-1)
#define CHG_PROTOCOL_BC12    0
#define CHG_PROTOCOL_PD      1
#define CHG_PROTOCOL_PPS     2
#define CHG_PROTOCOL_VOOC    3
#define CHG_PROTOCOL_UFCS    4
#define CHG_PROTOCOL_QC      5
#define CHG_PROTOCOL_MAX     6

/* Frozen Android 14 GKI 6.1 core kernel struct offsets (identical across 6.1.75..6.1.157) */
#define PDEV_DEV_OFF             0x010
#define PDEV_DRVDATA_OFF         0x0a8
#define DEV_OF_NODE_OFF          0x2e8

#define CPA_DEV_OFF              0x000
#define VC_DEV_OFF               0x000
#define VC_CHILD_NUM_OFF         0x020
#define VC_CHILD_LIST_OFF        0x028
#define VC_CHILD_MAX_CURR_OFF    0x014

#define PPS_BOOST_VOTER_NAME     "PPS_BOOST_VOTER"

/* Adaptive PPS taper-curve tiers (matched at plug-in via BASE_MAX_VOTER) */
#define PPS_TIER_55              0
#define PPS_TIER_49              1
#define PPS_TIER_45              2
#define PPS_TIER_33              3
#define PPS_TIER_30              4
#define PPS_TIER_COUNT           5

#define KERN_INFO "\001" "6"
#define KERN_ERR  "\001" "3"

struct device_node;
struct property;
struct device;
struct oplus_chg_ic_dev;
struct kernel_param;
struct votable;

struct cpa_prio_entry {
	s32 type;
	s32 power_mw;
	s32 max_power_mw;
	s32 dyn_max_power_mw;
};

/* Android 14 / arm64: fwnode_handle is 72 bytes with CONFIG_ANDROID_KABI_RESERVE=y */
struct node_prefix {
	const char *name;
	u32 phandle;
	u32 pad0;
	const char *full_name;
	u8 fwnode[72];
	void *properties;
	void *deadprops;
	struct device_node *parent;
	struct device_node *child;
	struct device_node *sibling;
};
_Static_assert(__builtin_offsetof(struct node_prefix, phandle) == 8, "device_node phandle offset");
_Static_assert(__builtin_offsetof(struct node_prefix, parent) == 112, "device_node parent offset");
_Static_assert(__builtin_offsetof(struct node_prefix, child) == 120, "device_node child offset");
_Static_assert(__builtin_offsetof(struct node_prefix, sibling) == 128, "device_node sibling offset");

struct ic_support_info {
	void *funcs;
	int func_num;
	void *virqs;
	int virq_num;
};

struct ic_cfg {
	const char *name;
	u32 type;
	int index;
	char manu_name[128];
	char fw_id[16];
	void *virq_data;
	int virq_num;
	struct ic_support_info support;
	void *(*get_func)(struct oplus_chg_ic_dev *, int);
	void *priv_data;
	struct device_node *of_node;
};
_Static_assert(__builtin_offsetof(struct ic_cfg, name) == 0, "IC cfg name offset");
_Static_assert(__builtin_offsetof(struct ic_cfg, virq_data) == 160, "IC cfg virq offset");
_Static_assert(__builtin_offsetof(struct ic_cfg, support) == 176, "IC cfg support offset");
_Static_assert(__builtin_offsetof(struct ic_cfg, get_func) == 208, "IC cfg get_func offset");
_Static_assert(__builtin_offsetof(struct ic_cfg, of_node) == 224, "IC cfg of_node offset");
_Static_assert(sizeof(struct ic_cfg) == 232, "IC cfg size");

/* Pure GKI 6.1 core kernel imports (zero cross-module CRC dependency on oplus_chg_v2) */
extern int _printk(const char *, ...);
extern int register_kprobe(void *);
extern void unregister_kprobe(void *);
extern struct device_node *of_find_node_opts_by_path(const char *, const char **);
extern struct property *of_find_property(const struct device_node *, const char *, int *);
extern int of_property_read_variable_u32_array(const struct device_node *, const char *, u32 *, size_t, size_t);
extern struct device_node *of_get_child_by_name(const struct device_node *, const char *);
extern void kfree(const void *);
extern void __module_get(void *);
extern unsigned long _raw_spin_lock_irqsave(void *);
extern void _raw_spin_unlock_irqrestore(void *, unsigned long);
extern void mutex_lock(void *);
extern void mutex_unlock(void *);
extern void *of_platform_device_create(struct device_node *, const char *, struct device *);
extern void put_device(struct device *);
extern char __this_module;

/* Module parameters: controls & origin/version identity */
int activate = 0;
int profile = 33;          /* writable hot-switch: 0 (stock), 33 (33W), 55 (55W) */
int pps_first = 0;         /* 0=UFCS/VOOC->PPS->PD, 1=PPS->UFCS/VOOC->PD (never put VOOC at slot[0] before CC PD finishes) */
int boost = 0;             /* writable hot-switch: 0=stock, 1=balanced silicon_1 boost, 2=turbo max-speed */
int ko_source = 0;         /* load origin tag: 0=unspecified, 1=ksu module, 2=onepps apk */
int ko_rev = 8;            /* baked-in monotonic build revision (r8: +3C Turbo-only thermal thresholds: 44/45/46C step, 47C normal->warm) */

/* Module parameters: verified per-firmware struct offsets (defaults: PJX110_16.0.2.400) */
int cpa_curr_off   = 0x308;
int cpa_dis_off    = 0x310;
int cpa_def_off    = 0x318;
int cpa_rdy_off    = 0x320;
int cpa_sup_off    = 0x328;
int cpa_xdef_off   = 0;     /* deprecated no-op (kept for CLI compatibility; 0x2b0 on 15_600 is not_ready_protocol_type) */
int cpa_prio_off   = 0x32c;
int cpa_stride     = 16;    /* 12 on ColorOS 15, 16 on ColorOS 16/17 */
int cpa_lock_off   = 0x3c0;
int vc_lock_off    = 0xc0;  /* 0 on ColorOS 15 (no mutex), 0xc0 on ColorOS 16/17 */
int pps_ostrat_off = 0x830; /* third_strategy = pps_ostrat_off + 8 */
int pps_fo_off     = 0x9e8; /* full_cool_sw_oplus; norm_sw=+4, norm_hw=+8, third=+16/+20/+24 */

/* Module parameters: diagnostics (read-only) */
int status = 0;
int failure_code = 0;
int module_pinned = 0;
int tree_attached = 0;
int adsp_registered = 0;
int adsp_initialized = 0;
int virtual_pps_created = 0;
int vc_updated = 0;
int cpa_updated = 0;
int pps_charge_created = 0;
int cpa_supported_before = 0;
int cpa_default_before = 0;
int cpa_curr_before = 0;
int cpa_slot5_before = 0;
int vc_max_curr_before = 0;
int vc_max_curr_after = 0;
int unflatten_verified = 0;
int cfi_hashes_match = 0;
int param_cfi_match = 0;
int runtime_symbols_match = 0;
int bcdev_verified = 0;
int cp_phandle = 0;
int dpdm_phandle = 0;
int adsp_phandle = 0;
int vpps_phandle = 0;
int active_profile = 0;    /* 0, 33, or 55 currently applied in RAM */
int active_boost = 0;      /* 0, 1 (balanced), or 2 (turbo) currently applied in RAM */
int pps_chip_verified = 0;
int pps_full_vbat_now = 0;
int led_filter_registered = 0;
int turbo_ready = 0;
int high_curr_verified = 0;
int high_temp_verified = 0;
int pps_high_temp_now = 0;
int adaptive_tiers_ready = 0;
int active_tier = 0;
int last_base_curr_ma = 0;

/* Writable persistent FDT buffer (of_fdt_unflatten_tree points property values into it) */
static unsigned char fdt_work_buf[sizeof(pps55_fdt_payload)] __attribute__((aligned(8)));

/* Persistent runtime handles (valid once g_active == 1) */
static int g_active = 0;
static struct device_node *tree_root;
static struct device_node *node_adsp;
static struct device_node *node_virtual_pps;
static struct device_node *node_pps_charge;
static struct device_node *node_soc;
static struct device_node *node_battery;
static struct device_node *node_cp;
static struct device_node *node_cpa;
static void *tree_allocation;
static void *cpa_topic;
static u8 *cpa_data;
static u8 *g_bat_pdev;
static struct device *g_bat_dev;
static u8 *g_soc_pdev;
static struct device *g_soc_dev;
static u8 *g_vc_pdev;
static struct device *g_vc_dev;
static u8 *g_vc_ic;
static struct oplus_chg_ic_dev *adsp_ic;
static void *virtual_pps_pdev;
static void *pps_charge_pdev;
static void *g_fn_mms_get_by_name;
static void *g_fn_mms_get_drvdata;
static void *g_fn_find_votable;
static void *g_fn_vote;
static void *g_fn_votable_add_check_func;
static void *g_fn_strategy_alloc_by_node;
static void *g_pps_curr_votable;
static void *g_pps_disable_votable;
static u8 *g_pps_chip;
static void *g_orig_oplus_strategy;
static void *g_orig_third_strategy;
static void *g_turbo_strategy;
static void *g_bal_tier_strat[PPS_TIER_COUNT];
static void *g_turbo_tier_strat[PPS_TIER_COUNT];
static volatile u32 *g_high_curr_ptr;
static volatile s32 *g_high_temp_ptr;
static volatile s32 *g_pps_high_temp_ptr;
static volatile s32 *g_def_high_temp_ptr;
static volatile s32 *g_lcf_high_temp_ptr;
static u32 g_orig_third_cool_sw;
static u32 g_orig_third_norm_sw;
static u32 g_orig_third_norm_hw;
static u32 g_oplus_cool_sw;
static u32 g_oplus_norm_sw;
static u32 g_oplus_norm_hw;

/* Saved stock CPA snapshot for exact zero-reboot restore to profile=0 */
static u32 g_orig_sup;
static u32 g_orig_def;
static struct cpa_prio_entry g_orig_table[CHG_PROTOCOL_MAX];

/* hlist (16), list (16), nmissed (8), addr (8), symbol_name (8), then tail */
static unsigned char kprobe_storage[256] __attribute__((aligned(16)));

__attribute__((no_sanitize("kcfi"), noinline))
static unsigned long guarded_lookup(void *address, const char *name)
{
	typedef unsigned long (*lookup_fn)(const char *);
	return ((lookup_fn)address)(name);
}

__attribute__((no_sanitize("kcfi"), noinline))
static void *guarded_unflatten(void *address, const unsigned long *blob,
			       struct device_node **root)
{
	typedef void *(*unflatten_fn)(const unsigned long *, struct device_node *, struct device_node **);
	return ((unflatten_fn)address)(blob, NULL, root);
}

__attribute__((no_sanitize("kcfi"), noinline))
static struct oplus_chg_ic_dev *guarded_ic_register(void *address, struct device *dev, void *cfg)
{
	typedef struct oplus_chg_ic_dev *(*reg_fn)(struct device *, void *);
	return ((reg_fn)address)(dev, cfg);
}

__attribute__((no_sanitize("kcfi"), noinline))
static int guarded_native_init(void *address, struct oplus_chg_ic_dev *ic)
{
	typedef int (*init_fn)(struct oplus_chg_ic_dev *);
	return ((init_fn)address)(ic);
}

__attribute__((no_sanitize("kcfi"), noinline))
static void *guarded_mms_get(void *address, const char *name)
{
	typedef void *(*get_fn)(const char *);
	return ((get_fn)address)(name);
}

__attribute__((no_sanitize("kcfi"), noinline))
static void *guarded_mms_drvdata(void *address, void *mms)
{
	typedef void *(*drvdata_fn)(void *);
	return ((drvdata_fn)address)(mms);
}

__attribute__((no_sanitize("kcfi"), noinline))
static void *guarded_of_find_device_by_node(void *address, struct device_node *np)
{
	typedef void *(*find_dev_fn)(struct device_node *);
	return ((find_dev_fn)address)(np);
}

__attribute__((no_sanitize("kcfi"), noinline))
static void *guarded_find_votable(void *address, const char *name)
{
	typedef void *(*find_v_fn)(const char *);
	return ((find_v_fn)address)(name);
}

__attribute__((no_sanitize("kcfi"), noinline))
static int guarded_vote(void *address, void *votable, const char *client,
			int state, int val, int step)
{
	typedef int (*vote_fn)(void *, const char *, _Bool, int, _Bool);
	return ((vote_fn)address)(votable, client, (_Bool)(state != 0), val, (_Bool)(step != 0));
}

__attribute__((no_sanitize("kcfi"), noinline))
static int guarded_votable_add_check_func(void *address, void *votable, void *check_fn)
{
	typedef int (*add_chk_fn)(void *, void *);
	return ((add_chk_fn)address)(votable, check_fn);
}

__attribute__((no_sanitize("kcfi"), noinline))
static void *guarded_strategy_alloc_by_node(void *address, const char *name,
					    struct device_node *node)
{
	typedef void *(*alloc_fn)(const char *, struct device_node *);
	return ((alloc_fn)address)(name, node);
}

static void *lookup(void *lookup_address, const char *name)
{
	return (void *)guarded_lookup(lookup_address, name);
}

static int cfi_is(void *address, u32 expected)
{
	return address && *(volatile u32 *)((u8 *)address - 4) == expected;
}

static int str_eq(const char *a, const char *b)
{
	if (!a || !b)
		return 0;
	while (*a && *b) {
		if (*a != *b)
			return 0;
		++a;
		++b;
	}
	return *a == *b;
}

static u32 read_be32(const u8 *p)
{
	return ((u32)p[0] << 24) | ((u32)p[1] << 16) | ((u32)p[2] << 8) | (u32)p[3];
}

static void write_be32(u8 *p, u32 v)
{
	p[0] = (u8)((v >> 24) & 0xffU);
	p[1] = (u8)((v >> 16) & 0xffU);
	p[2] = (u8)((v >> 8) & 0xffU);
	p[3] = (u8)(v & 0xffU);
}

static struct device_node *find_node(const char *path)
{
	return of_find_node_opts_by_path(path, NULL);
}

static int read_u32(struct device_node *node, const char *property, u32 *value)
{
	return of_property_read_variable_u32_array(node, property, value, 1, 1) == 1;
}

static int node_has_compatible(struct device_node *node)
{
	return node && of_find_property(node, "compatible", NULL) != NULL;
}

static struct device_node *child(struct device_node *parent, const char *name)
{
	return parent ? of_get_child_by_name(parent, name) : NULL;
}

static void vc_lock(void)
{
	if (vc_lock_off > 0 && g_vc_ic)
		mutex_lock(g_vc_ic + vc_lock_off);
}

static void vc_unlock(void)
{
	if (vc_lock_off > 0 && g_vc_ic)
		mutex_unlock(g_vc_ic + vc_lock_off);
}

static void cpa_read_slot(const u8 *cpa, int idx, struct cpa_prio_entry *out)
{
	const volatile s32 *p = (const volatile s32 *)(cpa + cpa_prio_off + idx * cpa_stride);
	out->type = p[0];
	out->power_mw = p[1];
	out->max_power_mw = p[2];
	out->dyn_max_power_mw = (cpa_stride == 16) ? p[3] : p[2];
}

static void cpa_write_slot(u8 *cpa, int idx, const struct cpa_prio_entry *in)
{
	volatile s32 *p = (volatile s32 *)(cpa + cpa_prio_off + idx * cpa_stride);
	p[0] = in->type;
	p[1] = in->power_mw;
	p[2] = in->max_power_mw;
	if (cpa_stride == 16)
		p[3] = in->dyn_max_power_mw;
}

static void dump_cpa_state(const char *tag, u8 *cpa)
{
	int i;
	s32 curr = *(volatile s32 *)(cpa + cpa_curr_off);
	u64 dis  = *(volatile u64 *)(cpa + cpa_dis_off);
	u32 def  = *(volatile u32 *)(cpa + cpa_def_off);
	u64 rdy  = *(volatile u64 *)(cpa + cpa_rdy_off);
	u32 sup  = *(volatile u32 *)(cpa + cpa_sup_off);

	_printk(KERN_INFO "PJX110_PPS_RUNTIME: [%s] cpa=%px curr=%d sup=0x%x def=0x%x rdy=0x%llx dis=0x%llx stride=%d\n",
		tag, cpa, curr, sup, def, rdy, dis, cpa_stride);
	for (i = 0; i < CHG_PROTOCOL_MAX; ++i) {
		struct cpa_prio_entry e;
		cpa_read_slot(cpa, i, &e);
		_printk(KERN_INFO "PJX110_PPS_RUNTIME: [%s] slot[%d]: type=%d power_mw=%d max_mw=%d dyn_max_mw=%d\n",
			tag, i, e.type, e.power_mw, e.max_power_mw, e.dyn_max_power_mw);
	}
}

static int select_tier_for_curr(int ma, int current_profile)
{
	if (ma <= 0)
		return (current_profile == 33) ? PPS_TIER_33 : PPS_TIER_55;
	if (ma > 4550)
		return PPS_TIER_55;
	if (ma > 4150)
		return PPS_TIER_49;
	if (ma > 3400)
		return PPS_TIER_45;
	if (ma > 2800)
		return PPS_TIER_33;
	return PPS_TIER_30;
}

static void *strategy_for_boost_tier(int eff_boost, int tier)
{
	void *s;

	if (tier < 0 || tier >= PPS_TIER_COUNT)
		tier = PPS_TIER_55;
	if (eff_boost == 2) {
		s = g_turbo_tier_strat[tier];
		if (s)
			return s;
		if (g_turbo_strategy)
			return g_turbo_strategy;
	}
	if (eff_boost >= 1) {
		s = g_bal_tier_strat[tier];
		if (s)
			return s;
		return g_orig_oplus_strategy;
	}
	return g_orig_third_strategy;
}

/*
 * Official OPLUS votable check_func callback registered strictly on PPS_CURR
 * (never touches global COOL_DOWN, VOOC/SuperVOOC, UFCS, or wired PD/QC).
 *  - BASE_MAX_VOTER: observes exact negotiated adapter current before monitor_work
 *    starts and installs the matching adaptive tier curve (55/49/45/33/30W) so
 *    non-55W chargers drop current within 2.5s instead of stalling and tripping
 *    premature CHG_FULL_VOTER exit into 2.8W trickle. Always allows BASE_MAX_VOTER.
 *  - boost=1 (balanced): rejects LED_ON_VOTER (-500 mA), COOL_DOWN_VOTER (PPS-only Horae
 *    throttle, leaving global COOL_DOWN 100% untouched for SuperVOOC 100W),
 *    ADAPTER_MAX_POWER (-1000 mA boot throttle), and HIDL_VOTER (ColorOS
 *    oplus,smart_charging_screenoff screen-off current cap, leaving VOOC/UFCS/WIRED_ICL untouched).
 *  - boost=2 (turbo):    also rejects LIMIT_FCL_VOTER (premature -60/-20 mV pre-throttle).
 * Hardware thermal (BATT_TEMP), BTB over-temp, IBAT over-current, and STEP_VOTER remain intact.
 * Unvoting (state == 0) is always permitted.
 */
int pps_boost_curr_filter(struct votable *votable, void *data,
			  const char *client_str, _Bool state,
			  int val, _Bool step)
{
	(void)votable;
	(void)data;
	(void)step;
	if (!state)
		return 0;

	if (str_eq(client_str, "BASE_MAX_VOTER") && val > 0) {
		last_base_curr_ma = val;
		if (active_boost > 0 && pps_chip_verified && g_pps_chip) {
			int tier = select_tier_for_curr(val, active_profile);
			void *chosen = strategy_for_boost_tier(active_boost, tier);
			if (chosen) {
				*(void * volatile *)(g_pps_chip + pps_ostrat_off + 8) = chosen;
				active_tier = tier;
			}
		}
		return 0;
	}

	if (active_boost <= 0)
		return 0;
	if (str_eq(client_str, "LED_ON_VOTER"))
		return -EINVAL;
	if (str_eq(client_str, "COOL_DOWN_VOTER"))
		return -EINVAL;
	if (str_eq(client_str, "ADAPTER_MAX_POWER"))
		return -EINVAL;
	if (str_eq(client_str, "HIDL_VOTER"))
		return -EINVAL;
	if (active_boost >= 2 && str_eq(client_str, "LIMIT_FCL_VOTER"))
		return -EINVAL;
	return 0;
}

static int ensure_pps_chip_verified(void)
{
	void *pps_topic;
	u8 *chip;
	void *oplus_strat, *third_strat;
	u32 o_cool, o_norm, o_hw;
	u32 t_cool, t_norm, t_hw;

	if (pps_chip_verified && g_pps_chip)
		return 1;
	if (!g_fn_mms_get_by_name || !g_fn_mms_get_drvdata)
		return 0;

	pps_topic = guarded_mms_get(g_fn_mms_get_by_name, "pps");
	if (!pps_topic)
		return 0;
	chip = (u8 *)guarded_mms_drvdata(g_fn_mms_get_drvdata, pps_topic);
	if (!chip)
		return 0;

	oplus_strat = *(void * volatile *)(chip + pps_ostrat_off);
	third_strat = *(void * volatile *)(chip + pps_ostrat_off + 8);
	o_cool = *(volatile u32 *)(chip + pps_fo_off);
	o_norm = *(volatile u32 *)(chip + pps_fo_off + 4);
	o_hw   = *(volatile u32 *)(chip + pps_fo_off + 8);
	t_cool = *(volatile u32 *)(chip + pps_fo_off + 16);
	t_norm = *(volatile u32 *)(chip + pps_fo_off + 20);
	t_hw   = *(volatile u32 *)(chip + pps_fo_off + 24);

	if (!oplus_strat || !third_strat || oplus_strat == third_strat ||
	    o_cool != 4570U || o_norm != 4575U || o_hw != 4585U ||
	    t_cool != 4470U || t_norm != 4470U || t_hw != 4480U) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: oplus_pps fingerprint mismatch (o=%u/%u/%u t=%u/%u/%u)\n",
			o_cool, o_norm, o_hw, t_cool, t_norm, t_hw);
		return 0;
	}

	g_pps_chip = chip;
	g_orig_oplus_strategy = oplus_strat;
	g_orig_third_strategy = third_strat;
	g_bal_tier_strat[PPS_TIER_55] = oplus_strat;
	g_turbo_tier_strat[PPS_TIER_55] = g_turbo_strategy;
	g_oplus_cool_sw = o_cool;
	g_oplus_norm_sw = o_norm;
	g_oplus_norm_hw = o_hw;
	g_orig_third_cool_sw = t_cool;
	g_orig_third_norm_sw = t_norm;
	g_orig_third_norm_hw = t_hw;
	pps_full_vbat_now = (int)t_norm;
	if (pps_fo_off >= 0x530) {
		volatile u32 *hc = (volatile u32 *)(chip + pps_fo_off - 0x30);
		volatile s32 *ht = (volatile s32 *)(chip + pps_fo_off - 0x48);
		volatile s32 *pht = (volatile s32 *)(chip + pps_fo_off - 0x78);
		volatile s32 *lcf = (volatile s32 *)(chip + pps_fo_off - 0x18);
		volatile s32 *def_a = (volatile s32 *)(chip + pps_fo_off - 0xb4);
		volatile s32 *def_b = (volatile s32 *)(chip + pps_fo_off - 0xbc);
		volatile s32 *def_hit = NULL;

		if (hc[0] == 3000U && hc[1] == 3000U && hc[2] == 2000U &&
		    hc[3] == 3000U && hc[4] == 3000U && hc[5] == 3000U) {
			g_high_curr_ptr = hc;
			high_curr_verified = 1;
		}

		/* Verify default_pps_normal_high_temp across all 21 PJX110 firmwares:
		 *  - Layout A (15.0.0.401..16.0.5.1001, 19 ROMs): fo - 0xb4 = [440, 200, -22, 120, 50, 350]
		 *  - Layout B (16.0.5.1301 & 17.0.1.200, 2 ROMs): fo - 0xbc = [440, 200, -22, 120, 50, -22, 350]
		 * Zero overlap: on Layout B, fo - 0xb4 holds -22 (not 440). */
		if (def_a[0] == 440 && def_a[1] == 200 && def_a[2] == -22 &&
		    def_a[3] == 120 && def_a[4] == 50 && def_a[5] == 350) {
			def_hit = def_a;
		} else if (def_b[0] == 440 && def_b[1] == 200 && def_b[2] == -22 &&
			   def_b[3] == 120 && def_b[4] == 50 && def_b[5] == -22 &&
			   def_b[6] == 350) {
			def_hit = def_b;
		}

		if (def_hit &&
		    ht[0] == 410 && ht[1] == 420 && ht[2] == 430 &&
		    ht[3] == 420 && ht[4] == 410 && ht[5] == 400 &&
		    pht[-1] == 350 && pht[0] == 440 && pht[1] == 530 &&
		    lcf[0] == 0 && lcf[1] == 200 && lcf[2] == 350 && lcf[3] == 440) {
			g_high_temp_ptr = ht;
			g_pps_high_temp_ptr = pht;
			g_def_high_temp_ptr = def_hit;
			g_lcf_high_temp_ptr = &lcf[3];
			high_temp_verified = 1;
			pps_high_temp_now = pht[0];
		} else {
			_printk(KERN_ERR "PJX110_PPS_RUNTIME: high_temp fingerprint mismatch (ht=%d/%d/%d pht=%d/%d/%d lcf3=%d defA=%d defB=%d)\n",
				ht[0], ht[1], ht[2], pht[-1], pht[0], pht[1], lcf[3], def_a[0], def_b[0]);
		}
	}
	pps_chip_verified = 1;
	return 1;
}

/*
 * Apply charging boost:
 *  0 = stock third-party curve (4460/4470/4480 mV) + stock Horae cool_down & voters & 41-43C/44C thermal
 *  1 = balanced silicon_1 12-step curve (4565/4560 mV + OCV-safe tail) + COOL_DOWN & LED_ON release + 41-43C/44C thermal
 *  2 = turbo max-speed silicon_1 curve (4565/4570 mV exit) + LIMIT_FCL filter + 44-46C step / 47C warm (+3C) thermal
 */
static int apply_boost_state(int want_boost, int current_profile)
{
	int effective = (current_profile != 0 && (want_boost == 1 || want_boost == 2)) ? want_boost : 0;
	int init_tier = (current_profile == 33) ? PPS_TIER_33 : PPS_TIER_55;
	s32 curr;

	if (effective == 2 && !g_turbo_strategy)
		effective = 1;

	if (!cpa_data)
		return -ENODEV;
	if (!ensure_pps_chip_verified())
		return -ENODEV;

	mutex_lock(cpa_data + cpa_lock_off);
	curr = *(volatile s32 *)(cpa_data + cpa_curr_off);
	if (curr != CHG_PROTOCOL_INVALID && curr != CHG_PROTOCOL_BC12) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: fast charge active (curr=%d), unplug charger before changing boost\n",
			curr);
		mutex_unlock(cpa_data + cpa_lock_off);
		return -EBUSY;
	}

	if (effective >= 1) {
		*(void * volatile *)(g_pps_chip + pps_ostrat_off + 8) =
			strategy_for_boost_tier(effective, init_tier);
		*(volatile u32 *)(g_pps_chip + pps_fo_off + 16) = g_oplus_cool_sw;
		*(volatile u32 *)(g_pps_chip + pps_fo_off + 20) = g_oplus_norm_sw;
		*(volatile u32 *)(g_pps_chip + pps_fo_off + 24) = g_oplus_norm_hw;
		pps_full_vbat_now = (int)g_oplus_norm_sw;
		active_tier = init_tier;
	} else {
		*(void * volatile *)(g_pps_chip + pps_ostrat_off + 8) = g_orig_third_strategy;
		*(volatile u32 *)(g_pps_chip + pps_fo_off + 16) = g_orig_third_cool_sw;
		*(volatile u32 *)(g_pps_chip + pps_fo_off + 20) = g_orig_third_norm_sw;
		*(volatile u32 *)(g_pps_chip + pps_fo_off + 24) = g_orig_third_norm_hw;
		pps_full_vbat_now = (int)g_orig_third_norm_sw;
		active_tier = 0;
	}

	if (g_high_curr_ptr) {
		if (effective == 2) {
			/* Struct order verified across all 21 PJX110 firmwares (C.20-C.39, F.12-F.18, 17.0.1.200):
			 * oplus_pps_probe stores DT [0..5] into [+0x00,+0x04,+0x08,+0x14,+0x10,+0x0c]:
			 * [0]=41C, [1]=42C, [2]=43C, [3]=42C_rec, [4]=41C_rec, [5]=40C_rec */
			g_high_curr_ptr[0] = 4500U;
			g_high_curr_ptr[1] = 4000U;
			g_high_curr_ptr[2] = 3000U;
			g_high_curr_ptr[3] = 3500U;
			g_high_curr_ptr[4] = 4000U;
			g_high_curr_ptr[5] = 4500U;
		} else if (effective == 1) {
			/* Smooth intermediate 41-43C thermal table for balanced mode: avoids 3000/2000 mA
			 * cliff on 49W/45W/33W chargers while keeping 44C+ warm protection 100% stock */
			g_high_curr_ptr[0] = 4000U;
			g_high_curr_ptr[1] = 3500U;
			g_high_curr_ptr[2] = 2500U;
			g_high_curr_ptr[3] = 3000U;
			g_high_curr_ptr[4] = 3500U;
			g_high_curr_ptr[5] = 4000U;
		} else {
			g_high_curr_ptr[0] = 3000U;
			g_high_curr_ptr[1] = 3000U;
			g_high_curr_ptr[2] = 2000U;
			g_high_curr_ptr[3] = 3000U;
			g_high_curr_ptr[4] = 3000U;
			g_high_curr_ptr[5] = 3000U;
		}
	}

	if (g_high_temp_ptr && g_pps_high_temp_ptr && g_def_high_temp_ptr && g_lcf_high_temp_ptr) {
		if (effective == 2) {
			/* Turbo-only +3.0C thermal raise (shell_temp in 0.1C units):
			 *  - Step throttle: [0..2]=44/45/46C, recovery [3..5]=45/44/43C (stock: 41/42/43C, rec 42/41/40C)
			 *  - Normal->Warm ceiling: 47.0C (stock: 44.0C); plug-in warm gate auto-rises 43.0C -> 46.0C
			 *  - LCF upper temp bound: 47.0C (stock: 44.0C)
			 *  - Hard over-temp cutoffs remain 100% stock: 51C curve cap, 53C over_high (52C plug-in), 80C BTB */
			g_high_temp_ptr[0] = 440;
			g_high_temp_ptr[1] = 450;
			g_high_temp_ptr[2] = 460;
			g_high_temp_ptr[3] = 450;
			g_high_temp_ptr[4] = 440;
			g_high_temp_ptr[5] = 430;
			*g_def_high_temp_ptr = 470;
			*g_pps_high_temp_ptr = 470;
			*g_lcf_high_temp_ptr = 470;
			pps_high_temp_now = 470;
		} else {
			/* Restore exact stock/balanced thermal thresholds (41/42/43C step, 44C normal->warm) */
			g_high_temp_ptr[0] = 410;
			g_high_temp_ptr[1] = 420;
			g_high_temp_ptr[2] = 430;
			g_high_temp_ptr[3] = 420;
			g_high_temp_ptr[4] = 410;
			g_high_temp_ptr[5] = 400;
			*g_def_high_temp_ptr = 440;
			*g_pps_high_temp_ptr = 440;
			*g_lcf_high_temp_ptr = 440;
			pps_high_temp_now = 440;
		}
	}
	mutex_unlock(cpa_data + cpa_lock_off);

	active_boost = effective;

	if (g_fn_vote) {
		if (!g_pps_curr_votable && g_fn_find_votable)
			g_pps_curr_votable = guarded_find_votable(g_fn_find_votable, "PPS_CURR");
		if (effective >= 1 && g_pps_curr_votable) {
			guarded_vote(g_fn_vote, g_pps_curr_votable, "LED_ON_VOTER", 0, 0, 0);
			guarded_vote(g_fn_vote, g_pps_curr_votable, "COOL_DOWN_VOTER", 0, 0, 0);
			guarded_vote(g_fn_vote, g_pps_curr_votable, "ADAPTER_MAX_POWER", 0, 0, 0);
			guarded_vote(g_fn_vote, g_pps_curr_votable, "HIDL_VOTER", 0, 0, 0);
		}
		if (effective >= 2 && g_pps_curr_votable)
			guarded_vote(g_fn_vote, g_pps_curr_votable, "LIMIT_FCL_VOTER", 0, 0, 0);
	}

	_printk(KERN_INFO "PJX110_PPS_RUNTIME: boost=%d (effective=%d, tier=%d, full_vbat=%d mV, led_filter=%d, turbo=%d, tiers=%d, hc=%d, ht=%d, high_temp=%d)\n",
		want_boost, effective, active_tier, pps_full_vbat_now, led_filter_registered, turbo_ready, adaptive_tiers_ready, high_curr_verified, high_temp_verified, pps_high_temp_now);
	return 0;
}

/*
 * Apply target runtime profile (0=stock, 33=33W, 55=55W) safely in RAM.
 * Must NOT be called while a fast-charge protocol is active.
 */
static int apply_runtime_profile(int target, int use_pps_first, int with_votables)
{
	struct cpa_prio_entry out_tbl[CHG_PROTOCOL_MAX];
	s32 curr;
	u8 *child_list;
	s32 child_num;
	u32 vc_curr;
	int i, pos;

	if (target != 0 && target != 33 && target != 55)
		return -EINVAL;
	if (!cpa_data || !g_vc_ic)
		return -ENODEV;

	/* Step 1: Verify idle & update CPA under CPA request_lock */
	mutex_lock(cpa_data + cpa_lock_off);
	curr = *(volatile s32 *)(cpa_data + cpa_curr_off);
	if (curr != CHG_PROTOCOL_INVALID && curr != CHG_PROTOCOL_BC12) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: fast charge active (curr=%d), unplug charger before switching\n",
			curr);
		mutex_unlock(cpa_data + cpa_lock_off);
		return -EBUSY;
	}

	if (target == 0) {
		/* Restore exact stock CPA state */
		for (i = 0; i < CHG_PROTOCOL_MAX; ++i)
			cpa_write_slot(cpa_data, i, &g_orig_table[i]);
		*(volatile u32 *)(cpa_data + cpa_sup_off) = g_orig_sup;
		*(volatile u32 *)(cpa_data + cpa_def_off) = g_orig_def;
	} else {
		s32 mw = target * 1000;
		struct cpa_prio_entry pps_entry;
		pps_entry.type = CHG_PROTOCOL_PPS;
		pps_entry.power_mw = 0;
		pps_entry.max_power_mw = mw;
		pps_entry.dyn_max_power_mw = mw;

		if (use_pps_first) {
			/* PPS first, then original 5 protocols in stock order (UFCS -> VOOC -> PD -> QC -> BC1.2).
			 * Never place VOOC at slot[0]: oplus_vooc_switch_check_work skips the pd_svooc check
			 * if it runs at t=0ms while wired_type is still DCP before CC PD/PPS completes, which
			 * steals DPDM onto sc8517 VOOCPHY and blocks PPS with -EBUSY. With PPS at slot[0],
			 * A-to-C SuperVOOC (DCP) still fails PPS check cleanly and falls through to VOOC 100W;
			 * default pps_first=0 keeps stock UFCS->VOOC->PPS so C-to-C SuperVOOC+PPS also wins. */
			out_tbl[0] = pps_entry;
			for (i = 0; i < 5; ++i)
				out_tbl[i + 1] = g_orig_table[i];
		} else {
			/* Keep UFCS & VOOC ahead of PPS (preserving 100W SuperVOOC & 33W UFCS),
			 * then PPS, then PD/QC/BC1.2 in original relative order. */
			pos = 0;
			for (i = 0; i < 5; ++i) {
				if (g_orig_table[i].type == CHG_PROTOCOL_UFCS ||
				    g_orig_table[i].type == CHG_PROTOCOL_VOOC)
					out_tbl[pos++] = g_orig_table[i];
			}
			out_tbl[pos++] = pps_entry;
			for (i = 0; i < 5; ++i) {
				if (g_orig_table[i].type != CHG_PROTOCOL_UFCS &&
				    g_orig_table[i].type != CHG_PROTOCOL_VOOC)
					out_tbl[pos++] = g_orig_table[i];
			}
		}
		for (i = 0; i < CHG_PROTOCOL_MAX; ++i)
			cpa_write_slot(cpa_data, i, &out_tbl[i]);
		*(volatile u32 *)(cpa_data + cpa_sup_off) = g_orig_sup | (1U << CHG_PROTOCOL_PPS);
		*(volatile u32 *)(cpa_data + cpa_def_off) = g_orig_def | (1U << CHG_PROTOCOL_PPS);
	}
	dump_cpa_state(target == 0 ? "stock" : (target == 55 ? "pps55" : "pps33"), cpa_data);
	mutex_unlock(cpa_data + cpa_lock_off);
	cpa_updated = 1;

	/* Step 2: Update virtual_cp input_curr_max_ma (5000mA for 55W, 3000mA for 0/33W) */
	vc_curr = (target == 55) ? 5000U : 3000U;
	vc_lock();
	child_num = *(volatile s32 *)(g_vc_ic + VC_CHILD_NUM_OFF);
	child_list = *(u8 * volatile *)(g_vc_ic + VC_CHILD_LIST_OFF);
	if (child_num == 1 && child_list) {
		*(volatile u32 *)(child_list + VC_CHILD_MAX_CURR_OFF) = vc_curr;
		vc_max_curr_after = (int)*(volatile u32 *)(child_list + VC_CHILD_MAX_CURR_OFF);
		vc_updated = 1;
	}
	vc_unlock();

	/* Step 3: Update native PPS_CURR (Min-votable) & PPS_DISABLE votables */
	if (with_votables && g_fn_vote) {
		if (!g_pps_curr_votable && g_fn_find_votable)
			g_pps_curr_votable = guarded_find_votable(g_fn_find_votable, "PPS_CURR");
		if (!g_pps_disable_votable && g_fn_find_votable)
			g_pps_disable_votable = guarded_find_votable(g_fn_find_votable, "PPS_DISABLE");

		if (target == 0) {
			if (g_pps_curr_votable)
				guarded_vote(g_fn_vote, g_pps_curr_votable, "MAX_VOTER", 1, 3000, 0);
			if (g_pps_disable_votable)
				guarded_vote(g_fn_vote, g_pps_disable_votable, "USER_VOTER", 1, 1, 0);
		} else {
			int ma = (target == 55) ? 5000 : 3000;
			if (g_pps_curr_votable)
				guarded_vote(g_fn_vote, g_pps_curr_votable, "MAX_VOTER", 1, ma, 0);
			if (g_pps_disable_votable)
				guarded_vote(g_fn_vote, g_pps_disable_votable, "USER_VOTER", 0, 0, 0);
		}
	}

	active_profile = target;
	profile = target;
	if (target == 0)
		boost = 0;
	if (with_votables && pps_chip_verified)
		apply_boost_state(boost, target);
	_printk(KERN_INFO "PJX110_PPS_RUNTIME: switched profile=%d (pps_first=%d, boost=%d, vc_curr=%d mA)\n",
		target, use_pps_first, active_boost, vc_max_curr_after);
	return 0;
}

static int parse_profile_str(const char *val, int *out)
{
	int v = 0;
	int digits = 0;
	if (!val)
		return -EINVAL;
	while (*val == ' ' || *val == '\t')
		++val;
	while (*val >= '0' && *val <= '9') {
		v = v * 10 + (*val - '0');
		if (v > 100)
			return -EINVAL;
		++val;
		++digits;
	}
	while (*val == ' ' || *val == '\t' || *val == '\n' || *val == '\r')
		++val;
	if (!digits || *val != '\0')
		return -EINVAL;
	if (v != 0 && v != 33 && v != 55)
		return -EINVAL;
	*out = v;
	return 0;
}

int pjx110_profile_set(const char *val, const struct kernel_param *kp)
{
	int parsed = 0;
	int rc;
	(void)kp;

	rc = parse_profile_str(val, &parsed);
	if (rc)
		return rc;

	if (!g_active) {
		profile = parsed;
		return 0;
	}
	if (parsed == active_profile)
		return 0;
	return apply_runtime_profile(parsed, pps_first, 1);
}

int pjx110_profile_get(char *buffer, const struct kernel_param *kp)
{
	int cur = g_active ? active_profile : profile;
	(void)kp;

	if (cur == 55) {
		buffer[0] = '5'; buffer[1] = '5'; buffer[2] = '\n'; buffer[3] = '\0';
		return 3;
	}
	if (cur == 33) {
		buffer[0] = '3'; buffer[1] = '3'; buffer[2] = '\n'; buffer[3] = '\0';
		return 3;
	}
	buffer[0] = '0'; buffer[1] = '\n'; buffer[2] = '\0';
	return 2;
}

int pjx110_pps_first_set(const char *val, const struct kernel_param *kp)
{
	int parsed = 0;
	int rc;
	(void)kp;

	if (!val)
		return -EINVAL;
	while (*val == ' ' || *val == '\t')
		++val;
	if (*val == '0')
		parsed = 0;
	else if (*val == '1')
		parsed = 1;
	else
		return -EINVAL;
	++val;
	while (*val == ' ' || *val == '\t' || *val == '\n' || *val == '\r')
		++val;
	if (*val != '\0')
		return -EINVAL;

	if (!g_active) {
		pps_first = parsed;
		return 0;
	}
	if (active_profile == 0 || parsed == pps_first) {
		pps_first = parsed;
		return 0;
	}
	rc = apply_runtime_profile(active_profile, parsed, 1);
	if (rc != 0)
		return rc;
	pps_first = parsed;
	return 0;
}

int pjx110_pps_first_get(char *buffer, const struct kernel_param *kp)
{
	(void)kp;
	buffer[0] = pps_first ? '1' : '0';
	buffer[1] = '\n';
	buffer[2] = '\0';
	return 2;
}

int pjx110_boost_set(const char *val, const struct kernel_param *kp)
{
	int parsed = 0;
	int rc;
	(void)kp;

	if (!val)
		return -EINVAL;
	while (*val == ' ' || *val == '\t')
		++val;
	if (*val == '0')
		parsed = 0;
	else if (*val == '1')
		parsed = 1;
	else if (*val == '2')
		parsed = 2;
	else
		return -EINVAL;
	++val;
	while (*val == ' ' || *val == '\t' || *val == '\n' || *val == '\r')
		++val;
	if (*val != '\0')
		return -EINVAL;

	if (!g_active) {
		boost = parsed;
		return 0;
	}
	if (parsed == boost &&
	    ((active_profile == 0 && active_boost == 0) ||
	     (active_profile != 0 &&
	      (active_boost == parsed || (parsed == 2 && !g_turbo_strategy && active_boost == 1))))) {
		return 0;
	}
	rc = apply_boost_state(parsed, active_profile);
	if (rc != 0)
		return rc;
	boost = parsed;
	return 0;
}

int pjx110_boost_get(char *buffer, const struct kernel_param *kp)
{
	int cur = g_active ? active_boost : boost;
	(void)kp;
	buffer[0] = (cur == 2) ? '2' : ((cur == 1) ? '1' : '0');
	buffer[1] = '\n';
	buffer[2] = '\0';
	return 2;
}

struct runtime_syms {
	void *unflatten;
	void *ic_register;
	void *g_bcdev_ptr;
	void *native_get_func;
	void *native_init;
	void *native_virqs;
	void *mms_get_by_name;
	void *mms_get_drvdata;
	void *tree_lock;
	void *of_find_dev;
	void *find_votable;
	void *vote;
	void *votable_add_check_func;
	void *strategy_alloc_by_node;
	void *param_set_int;
	void *param_get_int;
};

static int resolve_runtime_symbols(struct runtime_syms *s)
{
	void *lookup_address;

	*(const char **)(kprobe_storage + 48) = "kallsyms_lookup_name";
	if (register_kprobe(kprobe_storage)) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: register_kprobe failed\n");
		return 0;
	}
	lookup_address = *(void **)(kprobe_storage + 40);
	unregister_kprobe(kprobe_storage);

	if (!cfi_is(lookup_address, 0xaa7e236fU)) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: kallsyms_lookup_name CFI mismatch\n");
		return 0;
	}

	s->unflatten       = lookup(lookup_address, "of_fdt_unflatten_tree");
	s->ic_register     = lookup(lookup_address, "devm_oplus_chg_ic_register");
	s->g_bcdev_ptr     = lookup(lookup_address, "g_bcdev");
	s->native_get_func = lookup(lookup_address, "oplus_chg_adsp_pps_get_func");
	s->native_init     = lookup(lookup_address, "oplus_chg_adsp_pps_init");
	s->native_virqs    = lookup(lookup_address, "oplus_chg_adsp_pps_virq_table");
	s->mms_get_by_name = lookup(lookup_address, "oplus_mms_get_by_name");
	s->mms_get_drvdata = lookup(lookup_address, "oplus_mms_get_drvdata");
	s->tree_lock       = lookup(lookup_address, "devtree_lock");
	s->of_find_dev     = lookup(lookup_address, "of_find_device_by_node");
	s->find_votable    = lookup(lookup_address, "find_votable");
	s->vote            = lookup(lookup_address, "vote");
	s->votable_add_check_func = lookup(lookup_address, "votable_add_check_func");
	s->strategy_alloc_by_node = lookup(lookup_address, "oplus_chg_strategy_alloc_by_node");
	s->param_set_int   = lookup(lookup_address, "param_set_int");
	s->param_get_int   = lookup(lookup_address, "param_get_int");

	if (!cfi_is(s->unflatten, 0x448a0f7aU) ||
	    !cfi_is(s->ic_register, 0xd4b38cd1U) ||
	    !cfi_is(s->native_get_func, 0x662b7e98U) ||
	    !cfi_is(s->native_init, 0x801b77a2U) ||
	    !cfi_is(s->mms_get_by_name, 0x44062ffdU) ||
	    !cfi_is(s->mms_get_drvdata, 0x00ec9861U) ||
	    !cfi_is(s->find_votable, 0x5f24bcacU) ||
	    !cfi_is(s->vote, 0xef4879dbU) ||
	    !cfi_is(s->votable_add_check_func, 0x23b37acbU) ||
	    !cfi_is(s->strategy_alloc_by_node, 0x33ab2269U) ||
	    !s->g_bcdev_ptr || !s->native_virqs || !s->tree_lock ||
	    !s->of_find_dev || !s->param_set_int || !s->param_get_int) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: runtime symbol or CFI verification failed\n");
		return 0;
	}

	if (!cfi_is((void *)pps_boost_curr_filter, 0xffebab9eU)) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: pps_boost_curr_filter kCFI mismatch (0x%x != 0xffebab9e)\n",
			*(volatile u32 *)((u8 *)pps_boost_curr_filter - 4));
		return 0;
	}

	/* Verify our custom param_ops set/get kCFI words match kernel param_set_int / param_get_int */
	if (*(volatile u32 *)((u8 *)pjx110_profile_set - 4) != *(volatile u32 *)((u8 *)s->param_set_int - 4) ||
	    *(volatile u32 *)((u8 *)pjx110_profile_get - 4) != *(volatile u32 *)((u8 *)s->param_get_int - 4)) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: param_ops kCFI mismatch! set=0x%x vs 0x%x, get=0x%x vs 0x%x\n",
			*(volatile u32 *)((u8 *)pjx110_profile_set - 4),
			*(volatile u32 *)((u8 *)s->param_set_int - 4),
			*(volatile u32 *)((u8 *)pjx110_profile_get - 4),
			*(volatile u32 *)((u8 *)s->param_get_int - 4));
		return 0;
	}
	param_cfi_match = 1;
	g_fn_mms_get_by_name = s->mms_get_by_name;
	g_fn_mms_get_drvdata = s->mms_get_drvdata;
	g_fn_find_votable = s->find_votable;
	g_fn_vote = s->vote;
	g_fn_votable_add_check_func = s->votable_add_check_func;
	g_fn_strategy_alloc_by_node = s->strategy_alloc_by_node;
	return 1;
}

static int validate_offset_params(void)
{
	if (cpa_stride != 12 && cpa_stride != 16)
		return 0;
	if (cpa_curr_off < 0x100 || cpa_curr_off > 0x800 || (cpa_curr_off & 3))
		return 0;
	if (cpa_dis_off != cpa_curr_off + 8 ||
	    cpa_def_off != cpa_curr_off + 16 ||
	    cpa_rdy_off != cpa_curr_off + 24 ||
	    cpa_sup_off != cpa_curr_off + 32)
		return 0;
	if (cpa_xdef_off != 0 &&
	    (cpa_xdef_off < 0x200 || cpa_xdef_off > 0x600 || (cpa_xdef_off & 7)))
		return 0;
	if (cpa_prio_off < cpa_sup_off + 4 || cpa_prio_off > 0x800 || (cpa_prio_off & 3))
		return 0;
	if (cpa_lock_off < cpa_prio_off + 6 * cpa_stride || cpa_lock_off > 0x900 || (cpa_lock_off & 7))
		return 0;
	if (vc_lock_off != 0 && (vc_lock_off < 0x40 || vc_lock_off > 0x200 || (vc_lock_off & 7)))
		return 0;
	if (pps_ostrat_off < 0x400 || pps_ostrat_off > 0x1000 || (pps_ostrat_off & 7))
		return 0;
	if (pps_fo_off < 0x500 || pps_fo_off > 0x1400 || (pps_fo_off & 3))
		return 0;
	return 1;
}

static u32 find_max_live_phandle(struct device_node *root, void *tree_lock)
{
	unsigned long flags;
	struct device_node *cur;
	u32 max_ph = 0;
	unsigned int guard = 0;

	if (!root)
		return 0;

	flags = _raw_spin_lock_irqsave(tree_lock);
	cur = root;
	while (cur && guard++ < 65536U) {
		struct node_prefix *h = (struct node_prefix *)cur;
		if (h->phandle > max_ph && h->phandle < 0x7ffffff0U)
			max_ph = h->phandle;
		if (h->child) {
			cur = h->child;
		} else {
			while (cur && cur != root && !((struct node_prefix *)cur)->sibling)
				cur = ((struct node_prefix *)cur)->parent;
			if (!cur || cur == root)
				break;
			cur = ((struct node_prefix *)cur)->sibling;
		}
	}
	_raw_spin_unlock_irqrestore(tree_lock, flags);
	return max_ph;
}

static int collect_preflight(const struct runtime_syms *s)
{
	static const char *const pps_paths[] = {
		"/soc/qcom,pmic_glink/qcom,battery_charger/oplus,adsp_pps",
		"/soc/oplus,virtual_pps",
		"/soc/oplus,pps_charge"
	};
	static const char *const dep_paths[] = {
		"/soc",
		"/soc/qcom,pmic_glink/qcom,battery_charger",
		"/soc/oplus,ufcs_virtual_cp",
		"/soc/oplus,virtual_dpdm_switch",
		"/soc/oplus,cpa"
	};
	unsigned int i;
	struct device_node *n;
	u32 value;
	u8 *cpa_pdev;
	u8 *child_list;
	s32 child_num;
	void *bcdev_pdev;
	void *bcdev_global;
	int cpa_ok = 0;
	u32 slot_mask = 0;
	struct cpa_prio_entry slots[CHG_PROTOCOL_MAX];

	for (i = 0; i < 3; ++i) {
		if (find_node(pps_paths[i])) {
			_printk(KERN_ERR "PJX110_PPS_RUNTIME: PPS DT node already exists (%s), stock DTBO required\n",
				pps_paths[i]);
			return 0;
		}
	}

	for (i = 0; i < 5; ++i) {
		n = find_node(dep_paths[i]);
		if (!n || (i >= 2 && !node_has_compatible(n))) {
			_printk(KERN_ERR "PJX110_PPS_RUNTIME: missing dependency node %s\n", dep_paths[i]);
			return 0;
		}
		if (i == 0)
			node_soc = n;
		else if (i == 1)
			node_battery = n;
		else if (i == 2) {
			node_cp = n;
			if (!read_u32(n, "phandle", &value)) {
				_printk(KERN_ERR "PJX110_PPS_RUNTIME: missing cp_ic phandle\n");
				return 0;
			}
			cp_phandle = (int)value;
		} else if (i == 3) {
			if (!read_u32(n, "phandle", &value)) {
				_printk(KERN_ERR "PJX110_PPS_RUNTIME: missing dpdm_switch phandle\n");
				return 0;
			}
			dpdm_phandle = (int)value;
		} else if (i == 4) {
			node_cpa = n;
		}
	}

	if (!cp_phandle || !dpdm_phandle || cp_phandle == dpdm_phandle) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: invalid phandles cp=%d dpdm=%d\n", cp_phandle, dpdm_phandle);
		return 0;
	}

	g_soc_pdev = (u8 *)guarded_of_find_device_by_node(s->of_find_dev, node_soc);
	if (!g_soc_pdev) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: of_find_device_by_node(/soc) failed\n");
		return 0;
	}
	g_soc_dev = (struct device *)(g_soc_pdev + PDEV_DEV_OFF);
	if (*(struct device_node **)((u8 *)g_soc_dev + DEV_OF_NODE_OFF) != node_soc) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: soc dev->of_node mismatch\n");
		return 0;
	}

	g_bat_pdev = (u8 *)guarded_of_find_device_by_node(s->of_find_dev, node_battery);
	if (!g_bat_pdev) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: of_find_device_by_node(battery_charger) failed\n");
		return 0;
	}
	g_bat_dev = (struct device *)(g_bat_pdev + PDEV_DEV_OFF);
	bcdev_pdev = *(void **)(g_bat_pdev + PDEV_DRVDATA_OFF);
	bcdev_global = *(void * volatile *)s->g_bcdev_ptr;

	if (!bcdev_pdev || bcdev_pdev != bcdev_global ||
	    *(struct device **)((u8 *)bcdev_pdev + 0x00) != g_bat_dev ||
	    *(struct device_node **)((u8 *)g_bat_dev + DEV_OF_NODE_OFF) != node_battery) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: bcdev cross-check failed (pdev=%px global=%px)\n",
			bcdev_pdev, bcdev_global);
		return 0;
	}
	bcdev_verified = 1;

	g_vc_pdev = (u8 *)guarded_of_find_device_by_node(s->of_find_dev, node_cp);
	if (!g_vc_pdev) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: of_find_device_by_node(ufcs_virtual_cp) failed\n");
		return 0;
	}
	g_vc_dev = (struct device *)(g_vc_pdev + PDEV_DEV_OFF);
	g_vc_ic = *(u8 **)(g_vc_pdev + PDEV_DRVDATA_OFF);
	if (!g_vc_ic ||
	    *(struct device **)(g_vc_ic + VC_DEV_OFF) != g_vc_dev ||
	    *(struct device_node **)((u8 *)g_vc_dev + DEV_OF_NODE_OFF) != node_cp) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: virtual_cp cross-check failed\n");
		return 0;
	}
	vc_lock();
	child_num = *(volatile s32 *)(g_vc_ic + VC_CHILD_NUM_OFF);
	child_list = *(u8 * volatile *)(g_vc_ic + VC_CHILD_LIST_OFF);
	if (child_num != 1 || !child_list) {
		vc_unlock();
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: virtual_cp child_num=%d list=%px invalid\n",
			child_num, child_list);
		return 0;
	}
	vc_max_curr_before = (int)*(volatile u32 *)(child_list + VC_CHILD_MAX_CURR_OFF);
	vc_max_curr_after = vc_max_curr_before;
	vc_unlock();
	if (vc_max_curr_before != 3000) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: expected stock virtual_cp max_curr=3000, got %d\n",
			vc_max_curr_before);
		return 0;
	}

	cpa_topic = guarded_mms_get(s->mms_get_by_name, "cpa");
	if (!cpa_topic) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: oplus_mms_get_by_name(cpa) failed\n");
		return 0;
	}
	cpa_data = (u8 *)guarded_mms_drvdata(s->mms_get_drvdata, cpa_topic);
	cpa_pdev = (u8 *)guarded_of_find_device_by_node(s->of_find_dev, node_cpa);
	if (!cpa_data || !cpa_pdev ||
	    *(void **)(cpa_pdev + PDEV_DRVDATA_OFF) != (void *)cpa_data ||
	    *(void **)(cpa_data + CPA_DEV_OFF) != (void *)(cpa_pdev + PDEV_DEV_OFF)) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: cpa cross-check failed (data=%px pdev=%px)\n",
			cpa_data, cpa_pdev);
		if (cpa_pdev)
			put_device((struct device *)(cpa_pdev + PDEV_DEV_OFF));
		return 0;
	}
	put_device((struct device *)(cpa_pdev + PDEV_DEV_OFF));

	mutex_lock(cpa_data + cpa_lock_off);
	dump_cpa_state("preflight", cpa_data);
	cpa_curr_before = *(volatile s32 *)(cpa_data + cpa_curr_off);
	cpa_default_before = (int)*(volatile u32 *)(cpa_data + cpa_def_off);
	cpa_supported_before = (int)*(volatile u32 *)(cpa_data + cpa_sup_off);
	for (i = 0; i < CHG_PROTOCOL_MAX; ++i)
		cpa_read_slot(cpa_data, (int)i, &slots[i]);
	cpa_slot5_before = slots[5].type;

	/* Verify stock CPA fingerprint across both ColorOS 15 & ColorOS 16/17:
	 * default=0x1b, supported=0x3b, slot[5]=-1, slots[0..4] exact permutation of {BC12,PD,VOOC,UFCS,QC}. */
	for (i = 0; i < 5; ++i) {
		if (slots[i].type < 0 || slots[i].type >= CHG_PROTOCOL_MAX ||
		    slots[i].type == CHG_PROTOCOL_PPS) {
			slot_mask = 0;
			break;
		}
		slot_mask |= (1U << slots[i].type);
	}

	if (cpa_default_before == 0x1b &&
	    cpa_supported_before == 0x3b &&
	    slots[5].type == CHG_PROTOCOL_INVALID &&
	    slot_mask == 0x3bU) {
		g_orig_sup = (u32)cpa_supported_before;
		g_orig_def = (u32)cpa_default_before;
		for (i = 0; i < CHG_PROTOCOL_MAX; ++i)
			g_orig_table[i] = slots[i];
		cpa_ok = 1;
	} else {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: CPA stock fingerprint mismatch (def=0x%x sup=0x%x mask=0x%x slot5=%d)!\n",
			cpa_default_before, cpa_supported_before, slot_mask, cpa_slot5_before);
	}
	if (cpa_ok && activate &&
	    cpa_curr_before != CHG_PROTOCOL_INVALID &&
	    cpa_curr_before != CHG_PROTOCOL_BC12) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: fast charge active (curr=%d), unplug charger first!\n",
			cpa_curr_before);
		cpa_ok = 0;
	}
	mutex_unlock(cpa_data + cpa_lock_off);
	return cpa_ok;
}

static int prepare_detached_tree(const struct runtime_syms *s)
{
	struct device_node *dt_root, *soc_clone, *glink, *battery_clone;
	struct node_prefix *adsp_hdr, *vpps_hdr;
	u32 max_ph, new_adsp_ph, new_vpps_ph, value;
	size_t i;

	dt_root = ((struct node_prefix *)node_soc)->parent;
	max_ph = find_max_live_phandle(dt_root, s->tree_lock);
	if (max_ph < 100U || max_ph > 0x7ffff000U) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: invalid live DT max_phandle=%u\n", max_ph);
		return 0;
	}
	new_adsp_ph = max_ph + 1U;
	new_vpps_ph = max_ph + 2U;
	adsp_phandle = (int)new_adsp_ph;
	vpps_phandle = (int)new_vpps_ph;

	for (i = 0; i < sizeof(pps55_fdt_payload); ++i)
		fdt_work_buf[i] = pps55_fdt_payload[i];

	/* Verify template phandle slots match build-time payload before patching */
	if (read_be32(fdt_work_buf + FDT_OFF_ADSP_PH) != PROFILE_ADSP_PHANDLE ||
	    read_be32(fdt_work_buf + FDT_OFF_VPPS_PPS_IC) != PROFILE_ADSP_PHANDLE ||
	    read_be32(fdt_work_buf + FDT_OFF_VPPS_PH) != PROFILE_VIRTUAL_PPS_PHANDLE ||
	    read_be32(fdt_work_buf + FDT_OFF_PPSC_PPS_IC) != PROFILE_VIRTUAL_PPS_PHANDLE ||
	    read_be32(fdt_work_buf + FDT_OFF_PPSC_CP_IC) != PROFILE_CP_PHANDLE ||
	    read_be32(fdt_work_buf + FDT_OFF_PPSC_DPDM_IC) != PROFILE_DPDM_PHANDLE) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: FDT template phandle slot mismatch\n");
		return 0;
	}

	/* Patch live device phandles dynamically into persistent fdt_work_buf */
	write_be32(fdt_work_buf + FDT_OFF_ADSP_PH, new_adsp_ph);
	write_be32(fdt_work_buf + FDT_OFF_VPPS_PPS_IC, new_adsp_ph);
	write_be32(fdt_work_buf + FDT_OFF_VPPS_PH, new_vpps_ph);
	write_be32(fdt_work_buf + FDT_OFF_PPSC_PPS_IC, new_vpps_ph);
	write_be32(fdt_work_buf + FDT_OFF_PPSC_CP_IC, (u32)cp_phandle);
	write_be32(fdt_work_buf + FDT_OFF_PPSC_DPDM_IC, (u32)dpdm_phandle);

	tree_allocation = guarded_unflatten(s->unflatten,
					    (const unsigned long *)fdt_work_buf, &tree_root);
	if (!tree_allocation || !tree_root) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: of_fdt_unflatten_tree failed\n");
		return 0;
	}

	soc_clone = child(tree_root, "soc");
	glink = child(soc_clone, "qcom,pmic_glink");
	battery_clone = child(glink, "qcom,battery_charger");
	node_adsp = child(battery_clone, "oplus,adsp_pps");
	node_virtual_pps = child(soc_clone, "oplus,virtual_pps");
	node_pps_charge = child(soc_clone, "oplus,pps_charge");

	if (!node_adsp || !node_virtual_pps || !node_pps_charge) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: unflattened tree missing PPS child nodes\n");
		return 0;
	}

	adsp_hdr = (struct node_prefix *)node_adsp;
	vpps_hdr = (struct node_prefix *)node_virtual_pps;

	if (!str_eq(adsp_hdr->name, "oplus,adsp_pps") ||
	    adsp_hdr->phandle != new_adsp_ph ||
	    vpps_hdr->phandle != new_vpps_ph) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: unflattened node header/phandle mismatch\n");
		return 0;
	}
	if (!read_u32(node_adsp, "phandle", &value) || value != new_adsp_ph ||
	    !read_u32(node_virtual_pps, "phandle", &value) || value != new_vpps_ph ||
	    !read_u32(node_virtual_pps, "oplus,pps_ic", &value) || value != new_adsp_ph ||
	    !read_u32(node_pps_charge, "oplus,pps_ic", &value) || value != new_vpps_ph ||
	    !read_u32(node_pps_charge, "oplus,cp_ic", &value) || value != (u32)cp_phandle ||
	    !read_u32(node_pps_charge, "oplus,dpdm_switch_ic", &value) || value != (u32)dpdm_phandle ||
	    !read_u32(node_pps_charge, "oplus,curr_max_ma", &value) || value != 5000U) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: unflattened DT property verification failed\n");
		return 0;
	}

	((struct node_prefix *)battery_clone)->child = NULL;
	((struct node_prefix *)soc_clone)->child = glink;
	((struct node_prefix *)glink)->sibling = NULL;
	return 1;
}

static void attach_nodes(void *tree_lock)
{
	unsigned long flags;
	struct node_prefix *bat_hdr = (struct node_prefix *)node_battery;
	struct node_prefix *soc_hdr = (struct node_prefix *)node_soc;
	struct node_prefix *adsp_hdr = (struct node_prefix *)node_adsp;
	struct node_prefix *vpps_hdr = (struct node_prefix *)node_virtual_pps;
	struct node_prefix *pps_hdr = (struct node_prefix *)node_pps_charge;

	adsp_hdr->parent = node_battery;
	vpps_hdr->parent = node_soc;
	pps_hdr->parent = node_soc;

	flags = _raw_spin_lock_irqsave(tree_lock);
	adsp_hdr->sibling = bat_hdr->child;
	bat_hdr->child = node_adsp;

	vpps_hdr->sibling = soc_hdr->child;
	pps_hdr->sibling = node_virtual_pps;
	soc_hdr->child = node_pps_charge;
	_raw_spin_unlock_irqrestore(tree_lock, flags);

	tree_attached = 1;
}

static int register_adsp(const struct runtime_syms *s)
{
	struct ic_cfg cfg = { 0 };
	struct node_prefix *adsp_hdr = (struct node_prefix *)node_adsp;
	int i, rc;

	cfg.name = adsp_hdr->name; /* "oplus,adsp_pps" */
	cfg.type = 23;
	cfg.index = 0;
	for (i = 0; i < 9; ++i)
		cfg.manu_name[i] = "pps-adsp"[i];
	cfg.fw_id[0] = '0'; cfg.fw_id[1] = 'x'; cfg.fw_id[2] = '0'; cfg.fw_id[3] = '0';
	cfg.virq_data = s->native_virqs;
	cfg.virq_num = 3;
	cfg.get_func = (void *(*)(struct oplus_chg_ic_dev *, int))s->native_get_func;
	cfg.of_node = node_adsp;

	adsp_ic = guarded_ic_register(s->ic_register, g_bat_dev, &cfg);
	if (!adsp_ic) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: devm_oplus_chg_ic_register(adsp_pps) failed\n");
		return 0;
	}
	adsp_registered = 1;

	rc = guarded_native_init(s->native_init, adsp_ic);
	if (rc) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: oplus_chg_adsp_pps_init failed rc=%d\n", rc);
		return 0;
	}
	adsp_initialized = 1;
	return 1;
}

static int activate_runtime(const struct runtime_syms *s)
{
	int initial_probe_profile = (profile == 55) ? 55 : 33;
	int final_profile = profile;

	/* Pin module before first globally visible mutation; reboot restores stock cleanly. */
	__module_get(&__this_module);
	module_pinned = 1;

	attach_nodes(s->tree_lock);

	if (!register_adsp(s))
		return 10;

	virtual_pps_pdev = of_platform_device_create(node_virtual_pps, NULL, g_soc_dev);
	if (!virtual_pps_pdev)
		return 11;
	virtual_pps_created = 1;

	/* Set CPA & virtual_cp before pps_charge probes so initial probe sees valid CPA */
	if (apply_runtime_profile(initial_probe_profile, pps_first, 0) != 0)
		return 12;

	pps_charge_pdev = of_platform_device_create(node_pps_charge, NULL, g_soc_dev);
	if (!pps_charge_pdev)
		return 13;
	pps_charge_created = 1;

	/* Now PPS_CURR and PPS_DISABLE votables exist; apply exact requested profile (0/33/55) */
	if (apply_runtime_profile(final_profile, pps_first, 1) != 0)
		return 14;

	/* Register official votable check_func on PPS_CURR to filter LED_ON_VOTER when boost=1 */
	if (g_pps_curr_votable && g_fn_votable_add_check_func && !led_filter_registered) {
		if (guarded_votable_add_check_func(g_fn_votable_add_check_func,
						   g_pps_curr_votable,
						   (void *)pps_boost_curr_filter) == 0) {
			led_filter_registered = 1;
		}
	}

	/* Allocate optional turbo strategy (boost=2) and adaptive non-55W tier strategies */
	if (g_fn_strategy_alloc_by_node) {
		static const char *const bal_tier_names[PPS_TIER_COUNT] = {
			NULL,
			"pps_charge_bal_49_strategy",
			"pps_charge_bal_45_strategy",
			"pps_charge_bal_33_strategy",
			"pps_charge_bal_30_strategy",
		};
		static const char *const turbo_tier_names[PPS_TIER_COUNT] = {
			"pps_charge_turbo_strategy",
			"pps_charge_turbo_49_strategy",
			"pps_charge_turbo_45_strategy",
			"pps_charge_turbo_33_strategy",
			"pps_charge_turbo_30_strategy",
		};
		int t;
		for (t = 0; t < PPS_TIER_COUNT; ++t) {
			if (turbo_tier_names[t] && !g_turbo_tier_strat[t]) {
				struct device_node *tn = child(node_pps_charge, turbo_tier_names[t]);
				if (tn) {
					void *st = guarded_strategy_alloc_by_node(
						g_fn_strategy_alloc_by_node, "pps_ufcs_curve", tn);
					if (st && (u64)st < (u64)(-4095LL)) {
						g_turbo_tier_strat[t] = st;
						if (t == PPS_TIER_55) {
							g_turbo_strategy = st;
							turbo_ready = 1;
						} else {
							++adaptive_tiers_ready;
						}
					}
				}
			}
			if (bal_tier_names[t] && !g_bal_tier_strat[t]) {
				struct device_node *bn = child(node_pps_charge, bal_tier_names[t]);
				if (bn) {
					void *sb = guarded_strategy_alloc_by_node(
						g_fn_strategy_alloc_by_node, "pps_ufcs_curve", bn);
					if (sb && (u64)sb < (u64)(-4095LL)) {
						g_bal_tier_strat[t] = sb;
						++adaptive_tiers_ready;
					}
				}
			}
		}
	}

	/* Verify oplus_pps struct fingerprint & apply requested boost (0/1/2) */
	if (!ensure_pps_chip_verified())
		return 15;
	if (apply_boost_state(boost, final_profile) != 0)
		return 16;

	g_active = 1;
	status = 2;
	return 0;
}

static void release_refs(void)
{
	if (g_vc_dev) {
		put_device(g_vc_dev);
		g_vc_dev = NULL;
	}
	if (g_bat_dev) {
		put_device(g_bat_dev);
		g_bat_dev = NULL;
	}
	if (g_soc_dev) {
		put_device(g_soc_dev);
		g_soc_dev = NULL;
	}
}

__attribute__((section(".init.text")))
int init_module(void)
{
	struct runtime_syms s = { 0 };
	int rc;

	status = 0;
	if ((activate != 0 && activate != 1) ||
	    (profile != 0 && profile != 33 && profile != 55) ||
	    (pps_first != 0 && pps_first != 1) ||
	    (boost != 0 && boost != 1 && boost != 2) ||
	    (ko_source != 0 && ko_source != 1 && ko_source != 2) ||
	    !validate_offset_params()) {
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: invalid module params (act=%d prof=%d first=%d boost=%d src=%d)\n",
			activate, profile, pps_first, boost, ko_source);
		failure_code = 1;
		status = -1;
		return -EINVAL;
	}

	if (!resolve_runtime_symbols(&s)) {
		failure_code = 2;
		status = -2;
		return -95;
	}
	cfi_hashes_match = 1;
	runtime_symbols_match = 1;

	if (!collect_preflight(&s)) {
		release_refs();
		failure_code = 3;
		status = -3;
		return -ENODEV;
	}

	if (!prepare_detached_tree(&s)) {
		if (tree_allocation)
			kfree(tree_allocation);
		tree_allocation = NULL;
		release_refs();
		failure_code = 5;
		status = -5;
		return -EINVAL;
	}
	unflatten_verified = 1;

	if (!activate) {
		kfree(tree_allocation);
		tree_allocation = NULL;
		release_refs();
		status = 1;
		_printk(KERN_INFO "PJX110_PPS_RUNTIME: preflight PASSED (activate=0, profile=%d, adsp_ph=%d, vpps_ph=%d, cp_ph=%d, dpdm_ph=%d)\n",
			profile, adsp_phandle, vpps_phandle, cp_phandle, dpdm_phandle);
		return 0;
	}

	rc = activate_runtime(&s);
	/* Keep g_vc_dev / g_bat_dev / g_soc_dev released; g_vc_ic & cpa_data stay alive until reboot */
	release_refs();
	if (rc) {
		failure_code = rc;
		status = -rc;
		_printk(KERN_ERR "PJX110_PPS_RUNTIME: partial activation stage=%d; module pinned; reboot to reset\n", rc);
		return 0;
	}

	_printk(KERN_INFO "PJX110_PPS_RUNTIME: ZERO-FLASH HOT-SWITCH READY (profile=%d, pps_first=%d, boost=%d, tier=%d, tiers=%d, full_vbat=%d mV, vc_curr=%d mA, adsp_ph=%d, src=%d, rev=%d)\n",
		active_profile, pps_first, active_boost, active_tier, adaptive_tiers_ready, pps_full_vbat_now, vc_max_curr_after, adsp_phandle, ko_source, ko_rev);
	return 0;
}

__attribute__((section(".exit.text")))
void cleanup_module(void)
{
	_printk(KERN_INFO "PJX110_PPS_RUNTIME: unloaded\n");
}
