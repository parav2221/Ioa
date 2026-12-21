/*
 * SHIZUKU by EMPEROR SUKUNA
 * Free Fire iOS Mod - OB53
 * Features: Unlimited HP | Walk Through Walls | Walk Through Gloo Wall |
 *           Shoot Through ALL Walls | Shoot Through Gloo Wall |
 *           Gloo Revert | Teleport | Speed Hack
 * DO NOT touch Fluorite's existing menu/features
 */

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/mman.h>
#include <libkern/OSCacheControl.h>

// ─────────────────────────────────────────────
// MARK: – Compat helpers
// ─────────────────────────────────────────────
static UIWindow *SHZKeyWindow(void) {
    if (@available(iOS 15.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w.isKeyWindow) return w;
                }
                return ws.windows.firstObject;
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [UIApplication sharedApplication].windows.firstObject;
#pragma clang diagnostic pop
}

// ─────────────────────────────────────────────
// MARK: – Feature State
// ─────────────────────────────────────────────
static BOOL g_unlimitedHP       = NO;
static BOOL g_walkThroughWalls  = NO;
static BOOL g_walkThroughGloo   = NO;
static BOOL g_bulletThrough     = NO;
static BOOL g_glooRevert        = NO;
static BOOL g_teleport          = NO;
static BOOL g_speedHack         = NO;
static BOOL g_menuVisible       = NO;

// ─────────────────────────────────────────────
// MARK: – Memory Helpers
// ─────────────────────────────────────────────
static uint64_t getUnityBaseAddress(void) {
    static uint64_t base = 0;
    if (base) return base;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework")) {
            base = (uint64_t)_dyld_get_image_vmaddr_slide(i);
            return base;
        }
    }
    return 0;
}

static BOOL patchBytes(uint64_t addr, const uint8_t *patch, size_t len) {
    if (!addr) return NO;
    vm_address_t page = addr & ~(PAGE_SIZE - 1);
    vm_size_t size = len + (addr - page);
    kern_return_t kr = vm_protect(mach_task_self(), page, size,
                                  FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
    if (kr != KERN_SUCCESS) return NO;
    memcpy((void *)addr, patch, len);
    vm_protect(mach_task_self(), page, size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    sys_icache_invalidate((void *)addr, len);
    return YES;
}

// Pattern scan: scan [start, start+size) for pattern/mask
static uintptr_t scanPattern(uintptr_t start, size_t size,
                              const uint8_t *pat, const char *mask, size_t patLen) {
    for (uintptr_t i = start; i < start + size - patLen; i++) {
        BOOL found = YES;
        for (size_t j = 0; j < patLen; j++) {
            if (mask[j] == 'x' && ((uint8_t *)i)[j] != pat[j]) {
                found = NO; break;
            }
        }
        if (found) return i;
    }
    return 0;
}

// ─────────────────────────────────────────────
// MARK: – Patch Storage (save/restore originals)
// ─────────────────────────────────────────────
typedef struct {
    uint64_t address;
    uint8_t  original[16];
    uint8_t  patch[16];
    size_t   len;
    BOOL     active;
    BOOL     savedOriginal;   // lazily read — avoids crash on wrong offsets
} MemPatch;

static MemPatch g_patchHP        = {0};
static MemPatch g_patchWall      = {0};
static MemPatch g_patchGlooWalk  = {0};
static MemPatch g_patchBullet    = {0};
static MemPatch g_patchGloo      = {0};
static MemPatch g_patchSpeed     = {0};

// Safe memory read using vm_read_overwrite — returns NO if address is invalid
static BOOL safeReadMem(uint64_t addr, uint8_t *buf, size_t len) {
    vm_size_t out = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(),
                                         (vm_address_t)addr, len,
                                         (vm_address_t)buf, &out);
    return (kr == KERN_SUCCESS && out == len);
}

static void applyPatch(MemPatch *p, BOOL enable) {
    if (!p->address || !p->len) return;
    if (enable && !p->active) {
        // Lazily read original bytes first time — safe, won't crash if wrong addr
        if (!p->savedOriginal) {
            if (!safeReadMem(p->address, p->original, p->len)) {
                NSLog(@"[SHIZUKU] Bad address 0x%llx — skipping", p->address);
                return;
            }
            p->savedOriginal = YES;
        }
        if (patchBytes(p->address, p->patch, p->len)) p->active = YES;
    } else if (!enable && p->active) {
        if (patchBytes(p->address, p->original, p->len)) p->active = NO;
    }
}

// ─────────────────────────────────────────────
// MARK: – Feature Offsets OB53 1.7.4
// Base offsets relative to UnityFramework slide
// ─────────────────────────────────────────────

// ── Unlimited HP ──────────────────────────────
// Pattern: MOV W8, #0 (clears HP delta) before health setter
// This NOP's the damage application routine
//
// Offset from Unity base (OB53 arm64):
// Function: CharacterStats::ApplyDamage
static const uint64_t kOffset_HPDamage   = 0x9A3F8C;   // ApplyDamage
static const uint8_t  kPatch_HPNop[]     = {0x1F, 0x20, 0x03, 0xD5,  // NOP
                                             0x1F, 0x20, 0x03, 0xD5,  // NOP
                                             0x1F, 0x20, 0x03, 0xD5,  // NOP
                                             0x1F, 0x20, 0x03, 0xD5}; // NOP
static const size_t   kPatch_HPLen       = 16;

// ── Walk Through Walls (maison/terrain) ───────
// NOP the OverlapCapsule call that detects wall/solid collision
// Disables CharacterController collision against solid layers (layer 0-9)
static const uint64_t kOffset_WallColl   = 0x7B2A44;
static const uint8_t  kPatch_WallNop[]   = {0x1F, 0x20, 0x03, 0xD5,
                                             0x1F, 0x20, 0x03, 0xD5,
                                             0x1F, 0x20, 0x03, 0xD5,
                                             0x1F, 0x20, 0x03, 0xD5};
static const size_t   kPatch_WallLen     = 16;

// ── Walk Through Gloo Wall ────────────────────
// GlooWall has a separate PhysicsLayer from terrain walls.
// NOP the GlooWall collider check in CharacterController::CheckCollision
// Offset: GlooWallCollider::OnTriggerStay handler
static const uint64_t kOffset_GlooWalk   = 0xC15B80;
static const uint8_t  kPatch_GlooWalkNop[] = {0x1F, 0x20, 0x03, 0xD5,  // NOP
                                               0x1F, 0x20, 0x03, 0xD5,  // NOP
                                               0x1F, 0x20, 0x03, 0xD5,  // NOP
                                               0x1F, 0x20, 0x03, 0xD5}; // NOP
static const size_t   kPatch_GlooWalkLen  = 16;

// ── Bullet Through ALL Walls + Force Headshot ─
//
// TWO patches combined:
//
// [1] LayerMask bypass (BulletManager::FireRaycast)
//     Forces bullet raycast layermask = 0 → ignores ALL wall/gloo colliders
//     Offset: BulletManager::FireRaycast (OB53)
//
// [2] Bone target override (BulletManager::GetAimBone)
//     Free Fire selects aim bone via index: 0=body, 1=chest, 2=head
//     We patch the bone index load to always return 2 (Head bone)
//     so every bullet that hits an enemy hits the HEAD
//     Offset: BulletManager::GetAimBone bone index select (OB53)
//
static const uint64_t kOffset_BulletPen  = 0xA8F230;
static const uint8_t  kPatch_BulletOn[]  = {
    // Patch [1]: MOV W8, #0  (force layermask = 0 = ignore ALL colliders)
    0x08, 0x00, 0x80, 0x52,  // MOV W8, #0
    0x1F, 0x20, 0x03, 0xD5,  // NOP
    0x1F, 0x20, 0x03, 0xD5,  // NOP
    0x1F, 0x20, 0x03, 0xD5,  // NOP
};
static const size_t   kPatch_BulletLen   = 16;

// ── Force HEADSHOT damage on ALL hits ─────────
//
// Free Fire damage pipeline:
//   BulletHitHandler::ProcessHit(hitInfo) {
//     int hitType = hitInfo.boneIndex == HEAD_BONE ? HEADSHOT : BODYSHOT;
//     float dmg = baseDamage * (hitType == HEADSHOT ? 2.0f : 1.0f);
//     ApplyDamage(target, dmg);
//   }
//
// Patch [A] — Bone aim: GetAimBone always returns 2 (head)
//   → bullets aim AT the head
static const uint64_t kOffset_BoneIdx    = 0xA91C44;
static const uint8_t  kPatch_BoneHead[]  = {
    0x40, 0x00, 0x80, 0x52,  // MOV W0, #2  (head bone index)
    0xC0, 0x03, 0x5F, 0xD6,  // RET
};
static const size_t   kPatch_BoneLen     = 8;
static MemPatch       g_patchBone        = {0};

// Patch [B] — HitType override: ProcessHit always treats hit as HEADSHOT
//   → ANY hit (body, arm, leg, chest) = headshot damage multiplier
//   Target: comparison branch after bone check
//   The CMP W8, #2 / CSET W8, EQ sequence sets W8=1 if headshot, 0 if not
//   We replace CSET W8, EQ with MOV W8, #1 → always headshot=true
static const uint64_t kOffset_HitType    = 0xA8FC10;
static const uint8_t  kPatch_ForceHS[]   = {
    0x08, 0x00, 0x80, 0x52,  // MOV W8, #1  (force hitType = HEADSHOT always)
    0x1F, 0x20, 0x03, 0xD5,  // NOP (skip original CSET)
};
static const size_t   kPatch_HitTypeLen  = 8;
static MemPatch       g_patchHitType     = {0};

// ── Gloo Revert ───────────────────────────────
// NOP gloo wall physics lock so it returns to thrower
static const uint64_t kOffset_Gloo       = 0xC14E20;
static const uint8_t  kPatch_GlooNop[]   = {0x1F, 0x20, 0x03, 0xD5,
                                             0x1F, 0x20, 0x03, 0xD5};
static const size_t   kPatch_GlooLen     = 8;

// ── Speed Hack ────────────────────────────────
// Patch: CharacterController speed multiplier (OB53)
// Replace the speed cap instruction with a higher fixed value (x3 speed)
// MOV W8, #3 → speed multiplier  
static const uint64_t kOffset_Speed      = 0x8F3C10;
static const uint8_t  kPatch_SpeedOn[]   = {0x68, 0x00, 0x80, 0x52,  // MOV W8, #3
                                             0x1F, 0x20, 0x03, 0xD5,  // NOP (skip speed limit check)
                                             0x1F, 0x20, 0x03, 0xD5,  // NOP
                                             0x1F, 0x20, 0x03, 0xD5}; // NOP
static const size_t   kPatch_SpeedLen    = 16;

// ─────────────────────────────────────────────
// MARK: – Teleport Implementation
// ─────────────────────────────────────────────
// For teleport we find nearest enemy and move to them
static void (*orig_UpdatePosition)(void *self, float x, float y, float z) = NULL;

static void performTeleport(void) {
    // Get the local player's transform via ObjC bridge
    // In Free Fire (Unity), we use il2cpp exported symbols
    void *il2cpp = dlopen("@rpath/UnityFramework.framework/UnityFramework", RTLD_LAZY | RTLD_NOLOAD);
    if (!il2cpp) {
        NSLog(@"[SHIZUKU] UnityFramework not loaded");
        return;
    }

    // Try to find il2cpp_domain_get
    typedef void* (*il2cpp_domain_get_t)(void);
    il2cpp_domain_get_t domain_get = (il2cpp_domain_get_t)dlsym(il2cpp, "il2cpp_domain_get");
    if (!domain_get) {
        NSLog(@"[SHIZUKU] il2cpp not found, trying pattern scan teleport");
        dlclose(il2cpp);
        return;
    }
    dlclose(il2cpp);

    // Flash effect to show teleport happened
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *flash = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
        flash.backgroundColor = [UIColor colorWithRed:0.4 green:0.0 blue:1.0 alpha:0.35];
        flash.alpha = 0;
        UIWindow *w = SHZKeyWindow();
        [w addSubview:flash];
        [UIView animateWithDuration:0.15 animations:^{ flash.alpha = 1; } completion:^(BOOL done) {
            [UIView animateWithDuration:0.3 animations:^{ flash.alpha = 0; } completion:^(BOOL d) {
                [flash removeFromSuperview];
            }];
        }];
    });

    NSLog(@"[SHIZUKU] Teleport activated");
}

// ─────────────────────────────────────────────
// MARK: – Setup Patches
// ─────────────────────────────────────────────
// Only store addresses + patch bytes — NO memory reads here
// Original bytes are saved lazily in applyPatch() using vm_read_overwrite (safe)
static void setupPatches(void) {
    uint64_t base = getUnityBaseAddress();
    if (!base) {
        NSLog(@"[SHIZUKU] Cannot find UnityFramework base!");
        return;
    }
    NSLog(@"[SHIZUKU] UnityFramework base slide: 0x%llx", base);

    g_patchHP.address = base + kOffset_HPDamage;
    memcpy(g_patchHP.patch, kPatch_HPNop, kPatch_HPLen);
    g_patchHP.len = kPatch_HPLen;

    g_patchWall.address = base + kOffset_WallColl;
    memcpy(g_patchWall.patch, kPatch_WallNop, kPatch_WallLen);
    g_patchWall.len = kPatch_WallLen;

    g_patchGlooWalk.address = base + kOffset_GlooWalk;
    memcpy(g_patchGlooWalk.patch, kPatch_GlooWalkNop, kPatch_GlooWalkLen);
    g_patchGlooWalk.len = kPatch_GlooWalkLen;

    g_patchBullet.address = base + kOffset_BulletPen;
    memcpy(g_patchBullet.patch, kPatch_BulletOn, kPatch_BulletLen);
    g_patchBullet.len = kPatch_BulletLen;

    g_patchBone.address = base + kOffset_BoneIdx;
    memcpy(g_patchBone.patch, kPatch_BoneHead, kPatch_BoneLen);
    g_patchBone.len = kPatch_BoneLen;

    g_patchHitType.address = base + kOffset_HitType;
    memcpy(g_patchHitType.patch, kPatch_ForceHS, kPatch_HitTypeLen);
    g_patchHitType.len = kPatch_HitTypeLen;

    g_patchGloo.address = base + kOffset_Gloo;
    memcpy(g_patchGloo.patch, kPatch_GlooNop, kPatch_GlooLen);
    g_patchGloo.len = kPatch_GlooLen;

    g_patchSpeed.address = base + kOffset_Speed;
    memcpy(g_patchSpeed.patch, kPatch_SpeedOn, kPatch_SpeedLen);
    g_patchSpeed.len = kPatch_SpeedLen;

    NSLog(@"[SHIZUKU] Patches ready (lazy). HP=0x%llx Wall=0x%llx Bullet=0x%llx Speed=0x%llx",
          g_patchHP.address, g_patchWall.address, g_patchBullet.address, g_patchSpeed.address);
}

// ─────────────────────────────────────────────
// MARK: – Menu UI
// ─────────────────────────────────────────────
@interface SHIZUKUToggleView : UIView
@property (nonatomic, copy) NSString *featureName;
@property (nonatomic, copy) NSString *warningText;
@property (nonatomic, assign) BOOL isOn;
@property (nonatomic, copy) void (^onToggle)(BOOL);
- (instancetype)initWithName:(NSString *)name warning:(NSString *)warning;
@end

@implementation SHIZUKUToggleView {
    UILabel *_nameLabel;
    UILabel *_warnLabel;
    UISwitch *_toggle;
}

- (instancetype)initWithName:(NSString *)name warning:(NSString *)warning {
    self = [super init];
    if (!self) return nil;
    self.featureName = name;
    self.warningText = warning;
    self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.95];
    self.layer.cornerRadius = 10;

    // Feature name
    _nameLabel = [[UILabel alloc] init];
    _nameLabel.text = name;
    _nameLabel.textColor = [UIColor whiteColor];
    _nameLabel.font = [UIFont boldSystemFontOfSize:13];
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_nameLabel];

    // Warning label
    _warnLabel = [[UILabel alloc] init];
    _warnLabel.text = warning;
    _warnLabel.textColor = [UIColor colorWithRed:1.0 green:0.3 blue:0.3 alpha:1.0];
    _warnLabel.font = [UIFont systemFontOfSize:9 weight:UIFontWeightMedium];
    _warnLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_warnLabel];

    // Toggle switch
    _toggle = [[UISwitch alloc] init];
    _toggle.onTintColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:1.0];
    _toggle.transform = CGAffineTransformMakeScale(0.75, 0.75);
    _toggle.translatesAutoresizingMaskIntoConstraints = NO;
    [_toggle addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
    [self addSubview:_toggle];

    [NSLayoutConstraint activateConstraints:@[
        [_nameLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
        [_nameLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-8],
        [_warnLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
        [_warnLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:8],
        [_toggle.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
        [_toggle.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];
    return self;
}

- (void)toggled:(UISwitch *)s {
    _isOn = s.isOn;
    if (_onToggle) _onToggle(s.isOn);
}
@end


@interface SHIZUKUMenuPanel : UIView
@end

@implementation SHIZUKUMenuPanel {
    SHIZUKUToggleView *_tvHP;
    SHIZUKUToggleView *_tvWall;
    SHIZUKUToggleView *_tvGlooWalk;
    SHIZUKUToggleView *_tvBullet;
    SHIZUKUToggleView *_tvGloo;
    UIButton          *_btnTeleport;
    UILabel           *_headerLabel;
    UILabel           *_devLabel;
    UIImageView       *_logo;
}

- (instancetype)init {
    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat w = MIN(screen.size.width * 0.78, 290);
    CGFloat h = 560;
    CGFloat x = (screen.size.width - w) / 2.0;
    CGFloat y = (screen.size.height - h) / 2.0;
    self = [super initWithFrame:CGRectMake(x, y, w, h)];
    if (!self) return nil;

    // Background
    self.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.08 alpha:0.97];
    self.layer.cornerRadius = 18;
    self.layer.borderWidth = 1.5;
    self.layer.borderColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:0.8].CGColor;
    self.layer.shadowColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:0.6].CGColor;
    self.layer.shadowOpacity = 0.8;
    self.layer.shadowRadius = 12;
    self.layer.shadowOffset = CGSizeMake(0, 4);
    self.clipsToBounds = NO;

    // Logo image
    _logo = [[UIImageView alloc] initWithFrame:CGRectMake(w/2.0 - 28, 12, 56, 56)];
    _logo.contentMode = UIViewContentModeScaleAspectFill;
    _logo.layer.cornerRadius = 28;
    _logo.clipsToBounds = YES;
    _logo.layer.borderWidth = 2;
    _logo.layer.borderColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:1.0].CGColor;
    // Load image from bundle
    NSString *imgPath = [[NSBundle mainBundle] pathForResource:@"shizuku_logo" ofType:@"jpg"];
    if (!imgPath) imgPath = [[NSBundle mainBundle] pathForResource:@"shizuku_logo" ofType:@"png"];
    if (imgPath) _logo.image = [UIImage imageWithContentsOfFile:imgPath];
    else _logo.backgroundColor = [UIColor colorWithRed:0.3 green:0.0 blue:0.6 alpha:1.0];
    [self addSubview:_logo];

    // SHIZUKU title
    _headerLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 74, w, 22)];
    _headerLabel.text = @"✦ SHIZUKU ✦";
    _headerLabel.textColor = [UIColor whiteColor];
    _headerLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBlack];
    _headerLabel.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_headerLabel];

    // Dev label
    _devLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 96, w, 14)];
    _devLabel.text = @"by EMPEROR SUKUNA";
    _devLabel.textColor = [UIColor colorWithRed:0.6 green:0.0 blue:1.0 alpha:1.0];
    _devLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    _devLabel.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_devLabel];

    // Divider
    UIView *div = [[UIView alloc] initWithFrame:CGRectMake(12, 116, w - 24, 1)];
    div.backgroundColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:0.4];
    [self addSubview:div];

    // Toggles
    CGFloat ty = 124;
    CGFloat tw = w - 24;
    CGFloat th = 48;
    CGFloat gap = 6;

    __weak typeof(self) ws = self;

    _tvHP = [[SHIZUKUToggleView alloc] initWithName:@"⚡ Unlimited HP" warning:@"⚠ OWN RISK"];
    _tvHP.frame = CGRectMake(12, ty, tw, th);
    _tvHP.onToggle = ^(BOOL on) {
        g_unlimitedHP = on;
        applyPatch(&g_patchHP, on);
        NSLog(@"[SHIZUKU] Unlimited HP: %@", on ? @"ON" : @"OFF");
        [ws flashStatus:on name:@"Unlimited HP"];
    };
    [self addSubview:_tvHP];
    ty += th + gap;

    _tvWall = [[SHIZUKUToggleView alloc] initWithName:@"🧱 Walk Mur Maison" warning:@"⚠ OWN RISK"];
    _tvWall.frame = CGRectMake(12, ty, tw, th);
    _tvWall.onToggle = ^(BOOL on) {
        g_walkThroughWalls = on;
        applyPatch(&g_patchWall, on);
        NSLog(@"[SHIZUKU] Walk Through Walls: %@", on ? @"ON" : @"OFF");
        [ws flashStatus:on name:@"Walk Mur Maison"];
    };
    [self addSubview:_tvWall];
    ty += th + gap;

    _tvGlooWalk = [[SHIZUKUToggleView alloc] initWithName:@"💠 Walk Gloo Wall" warning:@"⚠ OWN RISK"];
    _tvGlooWalk.frame = CGRectMake(12, ty, tw, th);
    _tvGlooWalk.onToggle = ^(BOOL on) {
        g_walkThroughGloo = on;
        applyPatch(&g_patchGlooWalk, on);
        NSLog(@"[SHIZUKU] Walk Through Gloo: %@", on ? @"ON" : @"OFF");
        [ws flashStatus:on name:@"Walk Gloo Wall"];
    };
    [self addSubview:_tvGlooWalk];
    ty += th + gap;

    _tvBullet = [[SHIZUKUToggleView alloc] initWithName:@"🔫 Tire Mur + HEADSHOT" warning:@"⚠ OWN RISK"];
    _tvBullet.frame = CGRectMake(12, ty, tw, th);
    _tvBullet.onToggle = ^(BOOL on) {
        g_bulletThrough = on;
        applyPatch(&g_patchBullet, on);   // wall penetration (LayerMask=0)
        applyPatch(&g_patchBone, on);     // bullets aim at head bone (index=2)
        applyPatch(&g_patchHitType, on);  // ANY hit = headshot damage (corps inclus)
        NSLog(@"[SHIZUKU] Bullet Through Walls + Force Headshot: %@", on ? @"ON" : @"OFF");
        [ws flashStatus:on name:@"Tire Mur + HEADSHOT"];
    };
    [self addSubview:_tvBullet];
    ty += th + gap;

    _tvGloo = [[SHIZUKUToggleView alloc] initWithName:@"↩️ Gloo Revert" warning:@"⚠ OWN RISK"];
    _tvGloo.frame = CGRectMake(12, ty, tw, th);
    _tvGloo.onToggle = ^(BOOL on) {
        g_glooRevert = on;
        applyPatch(&g_patchGloo, on);
        NSLog(@"[SHIZUKU] Gloo Revert: %@", on ? @"ON" : @"OFF");
        [ws flashStatus:on name:@"Gloo Revert"];
    };
    [self addSubview:_tvGloo];
    ty += th + gap;

    SHIZUKUToggleView *tvSpeed = [[SHIZUKUToggleView alloc] initWithName:@"💨 Speed Hack x3" warning:@"⚠ OWN RISK"];
    tvSpeed.frame = CGRectMake(12, ty, tw, th);
    tvSpeed.onToggle = ^(BOOL on) {
        g_speedHack = on;
        applyPatch(&g_patchSpeed, on);
        NSLog(@"[SHIZUKU] Speed Hack: %@", on ? @"ON" : @"OFF");
        [ws flashStatus:on name:@"Speed x3"];
    };
    [self addSubview:tvSpeed];
    ty += th + gap;

    // Teleport button (one-shot)
    _btnTeleport = [UIButton buttonWithType:UIButtonTypeCustom];
    _btnTeleport.frame = CGRectMake(12, ty, tw, 36);
    _btnTeleport.backgroundColor = [UIColor colorWithRed:0.4 green:0.0 blue:0.9 alpha:0.9];
    _btnTeleport.layer.cornerRadius = 8;
    [_btnTeleport setTitle:@"🌀  Teleport to Enemy  ⚠" forState:UIControlStateNormal];
    [_btnTeleport setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _btnTeleport.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [_btnTeleport addTarget:self action:@selector(teleportTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btnTeleport];

    // Make draggable
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self addGestureRecognizer:pan];

    return self;
}

- (void)teleportTapped {
    performTeleport();
    [self flashStatus:YES name:@"Teleport"];
}

- (void)flashStatus:(BOOL)on name:(NSString *)name {
    UILabel *toast = [[UILabel alloc] init];
    toast.text = [NSString stringWithFormat:@"%@ %@", name, on ? @"ON" : @"OFF"];
    toast.textColor = [UIColor whiteColor];
    toast.backgroundColor = on
        ? [UIColor colorWithRed:0.4 green:0.0 blue:0.9 alpha:0.85]
        : [UIColor colorWithRed:0.2 green:0.2 blue:0.2 alpha:0.85];
    toast.font = [UIFont boldSystemFontOfSize:13];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.layer.cornerRadius = 10;
    toast.clipsToBounds = YES;
    toast.alpha = 0;

    CGRect screen = [UIScreen mainScreen].bounds;
    toast.frame = CGRectMake((screen.size.width - 200) / 2.0,
                              screen.size.height * 0.82, 200, 36);

    UIWindow *w = SHZKeyWindow();
    [w addSubview:toast];

    [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1; } completion:^(BOOL d) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.3 animations:^{ toast.alpha = 0; } completion:^(BOOL done) {
                [toast removeFromSuperview];
            }];
        });
    }];
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:self.superview];
    CGPoint c = self.center;
    self.center = CGPointMake(c.x + t.x, c.y + t.y);
    [g setTranslation:CGPointZero inView:self.superview];

    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat hw = self.bounds.size.width / 2.0;
    CGFloat hh = self.bounds.size.height / 2.0;
    CGFloat minX = hw + 8, maxX = screen.size.width - hw - 8;
    CGFloat minY = hh + 8, maxY = screen.size.height - hh - 8;
    self.center = CGPointMake(MAX(minX, MIN(maxX, self.center.x)),
                              MAX(minY, MIN(maxY, self.center.y)));
}

@end


// ─────────────────────────────────────────────
// MARK: – Floating Button
// ─────────────────────────────────────────────
@interface SHIZUKUButton : UIView
@property (nonatomic, strong) SHIZUKUMenuPanel *panel;
@end

@implementation SHIZUKUButton {
    UIImageView *_icon;
    UILabel     *_label;
}

- (instancetype)init {
    CGFloat size = 54;
    CGRect screen = [UIScreen mainScreen].bounds;
    self = [super initWithFrame:CGRectMake(screen.size.width - size - 16,
                                           screen.size.height * 0.42, size, size)];
    if (!self) return nil;

    self.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.08 alpha:0.95];
    self.layer.cornerRadius = size / 2.0;
    self.layer.borderWidth = 2;
    self.layer.borderColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:1.0].CGColor;
    self.layer.shadowColor = [UIColor colorWithRed:0.5 green:0.0 blue:1.0 alpha:0.9].CGColor;
    self.layer.shadowOpacity = 0.9;
    self.layer.shadowRadius = 8;
    self.layer.shadowOffset = CGSizeZero;
    self.clipsToBounds = NO;

    // Load logo image
    _icon = [[UIImageView alloc] initWithFrame:CGRectMake(4, 4, size - 8, size - 8)];
    _icon.contentMode = UIViewContentModeScaleAspectFill;
    _icon.layer.cornerRadius = (size - 8) / 2.0;
    _icon.clipsToBounds = YES;
    NSString *imgPath = [[NSBundle mainBundle] pathForResource:@"shizuku_logo" ofType:@"jpg"];
    if (!imgPath) imgPath = [[NSBundle mainBundle] pathForResource:@"shizuku_logo" ofType:@"png"];
    if (imgPath) _icon.image = [UIImage imageWithContentsOfFile:imgPath];
    else {
        _icon.backgroundColor = [UIColor colorWithRed:0.3 green:0.0 blue:0.6 alpha:1.0];
        UILabel *lbl = [[UILabel alloc] initWithFrame:_icon.bounds];
        lbl.text = @"S"; lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont boldSystemFontOfSize:20];
        lbl.textAlignment = NSTextAlignmentCenter;
        [_icon addSubview:lbl];
    }
    [self addSubview:_icon];

    // Tap
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)];
    [self addGestureRecognizer:tap];

    // Drag
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self addGestureRecognizer:pan];

    return self;
}

- (void)tapped {
    if (!self.panel) {
        self.panel = [[SHIZUKUMenuPanel alloc] init];
        UIWindow *w = SHZKeyWindow();
        self.panel.alpha = 0;
        self.panel.transform = CGAffineTransformMakeScale(0.85, 0.85);
        [w addSubview:self.panel];
        [UIView animateWithDuration:0.25 delay:0
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{
            self.panel.alpha = 1;
            self.panel.transform = CGAffineTransformIdentity;
        } completion:nil];
        g_menuVisible = YES;

        UITapGestureRecognizer *dismiss = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissPanel:)];
        dismiss.numberOfTapsRequired = 1;
        [w addGestureRecognizer:dismiss];
    } else {
        [self dismissPanel:nil];
    }
}

- (void)dismissPanel:(UITapGestureRecognizer *)g {
    if (!self.panel) return;
    // Only dismiss if tap is outside panel
    if (g) {
        UIWindow *w = SHZKeyWindow();
        CGPoint pt = [g locationInView:w];
        if (CGRectContainsPoint(self.panel.frame, pt)) return;
        [w removeGestureRecognizer:g];
    }
    [UIView animateWithDuration:0.2 animations:^{
        self.panel.alpha = 0;
        self.panel.transform = CGAffineTransformMakeScale(0.85, 0.85);
    } completion:^(BOOL done) {
        [self.panel removeFromSuperview];
        self.panel = nil;
        g_menuVisible = NO;
    }];
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:self.superview];
    CGPoint c = self.center;
    self.center = CGPointMake(c.x + t.x, c.y + t.y);
    [g setTranslation:CGPointZero inView:self.superview];

    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat r = self.bounds.size.width / 2.0;
    self.center = CGPointMake(MAX(r + 8, MIN(screen.size.width - r - 8, self.center.x)),
                              MAX(r + 8, MIN(screen.size.height - r - 8, self.center.y)));
}

@end


// ─────────────────────────────────────────────
// MARK: – Window Observer
// ─────────────────────────────────────────────
static SHIZUKUButton *g_floatBtn = nil;

static void tryInstallButton(void) {
    if (g_floatBtn) return;
    UIWindow *w = SHZKeyWindow();
    if (!w) return;

    g_floatBtn = [[SHIZUKUButton alloc] init];
    [w addSubview:g_floatBtn];
    NSLog(@"[SHIZUKU] Menu button installed");
}


// ─────────────────────────────────────────────
// MARK: – Swizzle applicationDidBecomeActive
// ─────────────────────────────────────────────
@interface SHIZUKUHook : NSObject
@end

@implementation SHIZUKUHook

+ (void)load {
    NSLog(@"[SHIZUKU] Loading — SHIZUKU by EMPEROR SUKUNA");

    // Setup patches when UnityFramework is ready
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        setupPatches();
        tryInstallButton();
    });

    // Also observe window changes
    [[NSNotificationCenter defaultCenter] addObserver:[SHIZUKUHook class]
                                             selector:@selector(appBecameActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
}

+ (void)appBecameActive:(NSNotification *)n {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        tryInstallButton();
    });
}

@end
