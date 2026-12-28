// SPDX-License-Identifier: GPL-2.0-only
#include "activation_profile.h"

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;

struct kernel_param;

extern int init_module(void);
extern void cleanup_module(void);
extern const char param_ops_int[];
extern int pjx110_profile_set(const char *val, const struct kernel_param *kp);
extern int pjx110_profile_get(char *buffer, const struct kernel_param *kp);
extern int pjx110_pps_first_set(const char *val, const struct kernel_param *kp);
extern int pjx110_pps_first_get(char *buffer, const struct kernel_param *kp);
extern int pjx110_boost_set(const char *val, const struct kernel_param *kp);
extern int pjx110_boost_get(char *buffer, const struct kernel_param *kp);

struct raw_module {
	u8 pad0[0x18];
	char name[56];
	u8 pad1[0x170 - 0x50];
	int (*init)(void);
	u8 pad2[0x3d8 - 0x178];
	void (*exit)(void);
	u8 pad3[0x440 - 0x3e0];
};
_Static_assert(sizeof(struct raw_module) == 0x440, "module size");

__attribute__((section(".gnu.linkonce.this_module"), used, aligned(64)))
struct raw_module __this_module = {
	.name = "pjx110_pps_runtime",
	.init = init_module,
	.exit = cleanup_module,
};

struct kernel_param_ops {
	u32 flags;
	int (*set)(const char *val, const struct kernel_param *kp);
	int (*get)(char *buffer, const struct kernel_param *kp);
	void (*free)(void *arg);
};
_Static_assert(sizeof(struct kernel_param_ops) == 32, "kernel_param_ops size");

static const struct kernel_param_ops profile_param_ops = {
	.flags = 0,
	.set = pjx110_profile_set,
	.get = pjx110_profile_get,
	.free = (void *)0,
};

static const struct kernel_param_ops pps_first_param_ops = {
	.flags = 0,
	.set = pjx110_pps_first_set,
	.get = pjx110_pps_first_get,
	.free = (void *)0,
};

static const struct kernel_param_ops boost_param_ops = {
	.flags = 0,
	.set = pjx110_boost_set,
	.get = pjx110_boost_get,
	.free = (void *)0,
};

struct raw_kernel_param {
	const char *name;
	void *mod;
	const void *ops;
	u16 perm;
	signed char level;
	u8 flags;
	u32 pad;
	void *arg;
};
_Static_assert(sizeof(struct raw_kernel_param) == 40, "parameter size");

#define PARAM_RO(var) \
	extern int var; \
	__attribute__((section("__param"), used, aligned(8))) \
	static const struct raw_kernel_param param_##var = { \
		.name = #var, .mod = &__this_module, .ops = param_ops_int, \
		.perm = 0444, .level = -1, .arg = &var \
	}

#define PARAM_RW(var, custom_ops) \
	extern int var; \
	__attribute__((section("__param"), used, aligned(8))) \
	static const struct raw_kernel_param param_##var = { \
		.name = #var, .mod = &__this_module, .ops = &(custom_ops), \
		.perm = 0644, .level = -1, .arg = &var \
	}

/* Control & identity parameters */
PARAM_RO(activate);
PARAM_RW(profile, profile_param_ops);
PARAM_RW(pps_first, pps_first_param_ops);
PARAM_RW(boost, boost_param_ops);
PARAM_RO(ko_source);
PARAM_RO(ko_rev);

/* Verified per-firmware struct offset parameters */
PARAM_RO(cpa_curr_off);
PARAM_RO(cpa_dis_off);
PARAM_RO(cpa_def_off);
PARAM_RO(cpa_rdy_off);
PARAM_RO(cpa_sup_off);
PARAM_RO(cpa_xdef_off);
PARAM_RO(cpa_prio_off);
PARAM_RO(cpa_stride);
PARAM_RO(cpa_lock_off);
PARAM_RO(vc_lock_off);
PARAM_RO(pps_ostrat_off);
PARAM_RO(pps_fo_off);

/* Diagnostic read-only parameters */
PARAM_RO(active_profile);
PARAM_RO(active_boost);
PARAM_RO(pps_chip_verified);
PARAM_RO(pps_full_vbat_now);
PARAM_RO(led_filter_registered);
PARAM_RO(turbo_ready);
PARAM_RO(high_curr_verified);
PARAM_RO(high_temp_verified);
PARAM_RO(pps_high_temp_now);
PARAM_RO(adaptive_tiers_ready);
PARAM_RO(active_tier);
PARAM_RO(last_base_curr_ma);
PARAM_RO(status);
PARAM_RO(failure_code);
PARAM_RO(module_pinned);
PARAM_RO(tree_attached);
PARAM_RO(adsp_registered);
PARAM_RO(adsp_initialized);
PARAM_RO(virtual_pps_created);
PARAM_RO(vc_updated);
PARAM_RO(cpa_updated);
PARAM_RO(pps_charge_created);
PARAM_RO(cpa_supported_before);
PARAM_RO(cpa_default_before);
PARAM_RO(cpa_curr_before);
PARAM_RO(cpa_slot5_before);
PARAM_RO(vc_max_curr_before);
PARAM_RO(vc_max_curr_after);
PARAM_RO(unflatten_verified);
PARAM_RO(cfi_hashes_match);
PARAM_RO(param_cfi_match);
PARAM_RO(runtime_symbols_match);
PARAM_RO(bcdev_verified);
PARAM_RO(cp_phandle);
PARAM_RO(dpdm_phandle);
PARAM_RO(adsp_phandle);
PARAM_RO(vpps_phandle);

struct version_info { u64 crc; char name[56]; };
__attribute__((section("__versions"), used, aligned(8)))
static const struct version_info versions[] = { ACTIVATION_PROFILE_VERSIONS };

#define INFO(name, text) \
	__attribute__((section(".modinfo"), used, aligned(1))) \
	static const char info_##name[] = text

INFO(vermagic, "vermagic=" ACTIVATION_PROFILE_VERMAGIC);
INFO(name, "name=pjx110_pps_runtime");
INFO(version, "version=8");
INFO(license, "license=GPL");
INFO(description, "description=PJX110 universal ColorOS 15/16/17 zero-flash hot-switch PPS (0/33/55W + boost)");
INFO(depends, "depends=");
INFO(parm1, "parm=activate:0=read-only preflight, 1=activate zero-flash hot-switch runtime");
INFO(parm2, "parm=profile:0=stock, 33=33W PPS, 55=55W PPS (writable live hot-switch)");
INFO(parm3, "parm=pps_first:0=UFCS/VOOC->PPS->PD, 1=PPS->UFCS/VOOC->PD (writable live hot-switch)");
INFO(parm4, "parm=boost:0=stock, 1=balanced silicon_1 boost, 2=turbo max-speed (writable live hot-switch)");
INFO(parm5, "parm=ko_source:0=unspecified, 1=ksu module, 2=onepps apk (read-only origin tag)");
INFO(parm6, "parm=ko_rev:monotonic kernel module revision (read-only)");

__asm__(".pushsection .plt,\"ax\",@progbits\n.balign 16\n.byte 0\n.popsection\n"
	".pushsection .init.plt,\"ax\",@progbits\n.balign 16\n.byte 0\n.popsection\n"
	".pushsection .text.ftrace_trampoline,\"ax\",@progbits\n.balign 16\n.byte 0\n.popsection\n");
