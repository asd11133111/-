#import "OTARootHelper.h"
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
#import <string.h>
#import <stdlib.h>
#import <errno.h>
#import <signal.h>
#import <sys/stat.h>
#import <sys/sysctl.h>

// 与 TrollStore TSUtil.m 完全一致的提权方式
#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t * __restrict, uid_t, uint32_t);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t * __restrict, uid_t);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t * __restrict, gid_t);

// OTADelay 逆向所得的三个系统路径（逐字）
#define kCPDir        @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles"
#define kCloudPlist   @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles/CloudConfigurationDetails.plist"
#define kUserSettings @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles/UserSettings.plist"
#define kManagedDir   @"/var/Managed Preferences/mobile"
#define kManagedFile  @"/var/Managed Preferences/mobile/com.apple.MobileAsset.plist"

// 内置 AlternateSU plist（逐字还原自插件包 data_ASUP）
static NSString *const kBuiltinASUP = @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
"<plist version=\"1.0\"><dict>\n"
"  <key>MobileAssetAssetAudience</key><string>c724cb61-e974-42d3-a911-ffd4dce11eda</string>\n"
"  <key>MobileAssetSUAllowOSVersionChange</key><false/>\n"
"  <key>MobileAssetSUAllowSameVersionFullReplacement</key><false/>\n"
"  <key>MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate</key><string>https://mesu.apple.com/assets/tvOS15DeveloperSeed</string>\n"
"  <key>MobileAssetServerURL-com.apple.MobileAsset.MobileSoftwareUpdate.UpdateBrain</key><string>https://mesu.apple.com/assets/tvOS15DeveloperSeed</string>\n"
"  <key>MobileAssetServerURL-com.apple.MobileAsset.RecoveryOSUpdate</key><string>https://mesu.apple.com/assets/tvOS15DeveloperSeed</string>\n"
"  <key>MobileAssetServerURL-com.apple.MobileAsset.RecoveryOSUpdateBrain</key><string>https://mesu.apple.com/assets/tvOS15DeveloperSeed</string>\n"
"</dict></plist>";

// 有 root 权限时才会尝试的 shell 路径（越狱机才有 /bin/sh）
static NSString *const kShellCandidates[] = {
    @"/bin/sh", @"/usr/bin/sh", @"/var/jb/bin/sh", @"/bin/bash", @"/var/jb/bin/bash"
};

#pragma mark - 工具

static NSString *errnoName(int e) {
    switch (e) {
        case 0:   return @"OK";
        case 1:   return @"EPERM 操作不允许";
        case 2:   return @"ENOENT 路径不存在";
        case 9:   return @"EBADF 非法文件句柄";
        case 13:  return @"EACCES 权限不足";
        case 22:  return @"EINVAL 参数非法";
        case 78:  return @"ENOSYS 系统不支持";
        default:  return [NSString stringWithFormat:@"errno %d", e];
    }
}

// 按进程名找 pid 并 SIGKILL（替代不存在的 killall 命令）
static int killProcessesNamed(const char *name) {
    int killed = 0;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return 0;
    struct kinfo_proc *procs = (struct kinfo_proc *)malloc(len);
    if (!procs) return 0;
    if (sysctl(mib, 4, procs, &len, NULL, 0) == 0) {
        int count = (int)(len / sizeof(struct kinfo_proc));
        for (int i = 0; i < count; i++) {
            if (strcmp(procs[i].kp_proc.p_comm, name) == 0) {
                if (kill(procs[i].kp_proc.p_pid, SIGKILL) == 0) killed++;
            }
        }
    }
    free(procs);
    return killed;
}

@implementation OTARootHelper

#pragma mark - 后端一：拉起自身（root helper 模式）
// iOS 系统里没有 /bin/sh，posix_spawn 会返回 ENOENT(-2)。
// 正确做法和 TrollStore 一致：不是执行 shell，而是拉起一个真实二进制。
// 这里让本 App 自己充当 root helper —— 用 persona override 把自己再拉起一遍，
// 子进程以 uid 0 运行，直接用 Foundation / POSIX 完成文件操作，全程不需要 shell。

+ (NSString *)spawnSelfAsRoot:(NSArray *)args {
    NSString *exe = [[NSBundle mainBundle] executablePath];
    if (exe.length == 0) return @"ERR:找不到自身可执行路径";

    NSMutableArray *all = [NSMutableArray arrayWithObject:exe];
    [all addObject:@"--root-helper"];
    [all addObjectsFromArray:args];

    NSUInteger argCount = all.count;
    char **argsC = (char **)calloc(argCount + 1, sizeof(char *));
    for (NSUInteger i = 0; i < argCount; i++) {
        argsC[i] = strdup([[all objectAtIndex:i] UTF8String]);
    }
    argsC[argCount] = NULL;

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    posix_spawnattr_set_persona_uid_np(&attr, 0);
    posix_spawnattr_set_persona_gid_np(&attr, 0);

    posix_spawn_file_actions_t action;
    posix_spawn_file_actions_init(&action);
    int outPipe[2];
    pipe(outPipe);
    posix_spawn_file_actions_adddup2(&action, outPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&action, outPipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&action, outPipe[0]);

    pid_t pid = -1;
    int spawnError = posix_spawn(&pid, [exe fileSystemRepresentation], &action, &attr,
                                 (char *const *)argsC, NULL);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&action);
    for (NSUInteger i = 0; i < argCount; i++) free(argsC[i]);
    free(argsC);

    if (spawnError != 0) {
        close(outPipe[0]);
        close(outPipe[1]);
        return [NSString stringWithFormat:@"ERR:root helper 启动失败 %d(%@)",
                spawnError, errnoName(spawnError)];
    }

    close(outPipe[1]);
    NSMutableData *outData = [NSMutableData data];
    char buf[4096];
    ssize_t n;
    while ((n = read(outPipe[0], buf, sizeof(buf))) > 0) {
        [outData appendBytes:buf length:n];
    }
    close(outPipe[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    NSString *output = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
    int code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    if (code == 0) return @"OK";
    return [NSString stringWithFormat:@"ERR:helper 退出码 %d %@", code, output];
}

#pragma mark - 后端二：shell（仅越狱机上有 /bin/sh 时可用）

+ (NSString *)availableShell {
    for (NSUInteger i = 0; i < sizeof(kShellCandidates) / sizeof(kShellCandidates[0]); i++) {
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:kShellCandidates[i]]) {
            return kShellCandidates[i];
        }
    }
    return nil;
}

+ (NSString *)runShellCommand:(NSString *)command {
    NSString *shell = [self availableShell];
    if (!shell) {
        return @"ERR:本机没有 shell（iOS 不含 /bin/sh），且 root helper 方式不可用";
    }
    NSArray *args = @[shell, @"-c", command];
    NSUInteger argCount = args.count;
    char **argsC = (char **)calloc(argCount + 1, sizeof(char *));
    for (NSUInteger i = 0; i < argCount; i++) {
        argsC[i] = strdup([[args objectAtIndex:i] UTF8String]);
    }
    argsC[argCount] = NULL;

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    posix_spawnattr_set_persona_uid_np(&attr, 0);
    posix_spawnattr_set_persona_gid_np(&attr, 0);

    posix_spawn_file_actions_t action;
    posix_spawn_file_actions_init(&action);
    int outPipe[2];
    pipe(outPipe);
    posix_spawn_file_actions_adddup2(&action, outPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&action, outPipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&action, outPipe[0]);

    pid_t pid = -1;
    int spawnError = posix_spawn(&pid, [shell UTF8String], &action, &attr,
                                 (char *const *)argsC, NULL);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&action);
    for (NSUInteger i = 0; i < argCount; i++) free(argsC[i]);
    free(argsC);

    if (spawnError != 0) {
        close(outPipe[0]);
        close(outPipe[1]);
        return [NSString stringWithFormat:@"ERR:spawn 失败 %d(%@)", spawnError, errnoName(spawnError)];
    }

    close(outPipe[1]);
    NSMutableData *outData = [NSMutableData data];
    char buf[4096];
    ssize_t n;
    while ((n = read(outPipe[0], buf, sizeof(buf))) > 0) {
        [outData appendBytes:buf length:n];
    }
    close(outPipe[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    NSString *output = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
    int code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    return [NSString stringWithFormat:@"退出码 %d\n%@", code, output];
}

#pragma mark - 结构化操作（两种后端都支持）

// 把系统 plist 拷到工作目录并放开权限
+ (NSString *)rootPull:(NSString *)systemPath to:(NSString *)dest {
    NSString *helper = [self spawnSelfAsRoot:@[@"pull", systemPath, dest]];
    if ([helper hasPrefix:@"OK"]) return helper;

    NSString *cmd = [NSString stringWithFormat:
        @"cp -f '%@' '%@' >/dev/null 2>&1 && chmod 666 '%@' >/dev/null 2>&1 && echo PULL_OK",
        systemPath, dest, dest];
    NSString *sh = [self runShellCommand:cmd];
    if ([sh containsString:@"PULL_OK"]) return @"OK";
    return [NSString stringWithFormat:@"%@\n(shell: %@)", helper, sh];
}

// 把工作副本拷回系统路径，恢复 root:wheel 0644
+ (NSString *)rootPush:(NSString *)src to:(NSString *)systemPath {
    NSString *helper = [self spawnSelfAsRoot:@[@"push", src, systemPath]];
    if ([helper hasPrefix:@"OK"]) return helper;

    NSString *cmd = [NSString stringWithFormat:
        @"cp -f '%@' '%@' >/dev/null 2>&1 && chown root:wheel '%@' >/dev/null 2>&1 && chmod 644 '%@' >/dev/null 2>&1 && echo PUSH_OK",
        src, systemPath, systemPath, systemPath];
    NSString *sh = [self runShellCommand:cmd];
    if ([sh containsString:@"PUSH_OK"]) return @"OK";
    return [NSString stringWithFormat:@"%@\n(shell: %@)", helper, sh];
}

// 安装到受管偏好目录（自动建目录 + root:wheel 0644）
+ (NSString *)rootInstall:(NSString *)src to:(NSString *)dst {
    NSString *helper = [self spawnSelfAsRoot:@[@"install", src, dst]];
    if ([helper hasPrefix:@"OK"]) return helper;

    NSString *cmd = [NSString stringWithFormat:
        @"mkdir -p '%@' && cp -f '%@' '%@' && chown root:wheel '%@' && chmod 644 '%@' && echo INSTALL_OK",
        [dst stringByDeletingLastPathComponent], src, dst, dst, dst];
    NSString *sh = [self runShellCommand:cmd];
    if ([sh containsString:@"INSTALL_OK"]) return @"OK";
    return [NSString stringWithFormat:@"%@\n(shell: %@)", helper, sh];
}

+ (NSString *)rootRemove:(NSString *)path {
    NSString *helper = [self spawnSelfAsRoot:@[@"remove", path]];
    if ([helper hasPrefix:@"OK"]) return helper;

    NSString *cmd = [NSString stringWithFormat:@"rm -f '%@' && echo REMOVE_OK", path];
    NSString *sh = [self runShellCommand:cmd];
    if ([sh containsString:@"REMOVE_OK"]) return @"OK";
    return [NSString stringWithFormat:@"%@\n(shell: %@)", helper, sh];
}

// 杀掉指定守护进程，让系统重新读取配置
+ (NSString *)rootKill:(NSString *)processName {
    NSString *helper = [self spawnSelfAsRoot:@[@"kill", processName]];
    if ([helper hasPrefix:@"OK"]) return helper;

    NSString *cmd = [NSString stringWithFormat:
        @"killall -9 '%@' >/dev/null 2>&1; echo KILL_OK", processName];
    NSString *sh = [self runShellCommand:cmd];
    if ([sh containsString:@"KILL_OK"]) return @"OK";
    return [NSString stringWithFormat:@"%@\n(shell: %@)", helper, sh];
}

#pragma mark - 对外接口

// 以 root 执行一条 shell 命令（保留兼容；无 shell 时会明确提示）
+ (NSString *)runRootCommand:(NSString *)command {
    return [self runShellCommand:command];
}

// 杀进程（供「重启生效」使用）
+ (NSString *)killProcess:(NSString *)processName {
    return [self rootKill:processName];
}

// App 可读写的临时目录（root 也能访问）
+ (NSString *)workDir {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return paths.firstObject ?: NSTemporaryDirectory();
}

#pragma mark - 通用：读系统 plist → 修改 → 写回

// 把系统 plist 拷到工作目录并放开权限，返回工作副本路径
+ (NSString *)pullPlist:(NSString *)systemPath toName:(NSString *)name {
    NSString *tmp = [[self workDir] stringByAppendingPathComponent:name];
    [self rootPull:systemPath to:tmp];
    return tmp;
}

// 把工作副本拷回系统路径，恢复 root:wheel 0644
+ (NSString *)pushPlist:(NSString *)tmp toPath:(NSString *)systemPath {
    return [self rootPush:tmp to:systemPath];
}

#pragma mark - 监督状态

+ (NSString *)setSupervision:(BOOL)on {
    NSString *tmp = [self pullPlist:kCloudPlist toName:@"ccd.plist"];
    NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:tmp];
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:(old ?: [NSDictionary dictionary])];
    [d setObject:[NSNumber numberWithBool:on] forKey:@"IsSupervised"];
    BOOL wrote = [d writeToFile:tmp atomically:YES];
    if (!wrote) return @"WRITE_TMP_FAIL";
    NSString *out = [self pushPlist:tmp toPath:kCloudPlist];
    // 刷新配置与设置守护进程
    [self rootKill:@"profiled"];
    [self rootKill:@"Preferences"];
    if ([out containsString:@"OK"]) return @"SUPERVISION_OK";
    return [NSString stringWithFormat:@"SUPERVISION_FAIL\n%@", out];
}

+ (NSString *)enableSupervisionResult:(BOOL *)success {
    NSString *out = [self setSupervision:YES];
    if (success) *success = [out containsString:@"SUPERVISION_OK"];
    return out;
}

+ (NSString *)disableSupervisionResult:(BOOL *)success {
    NSString *out = [self setSupervision:NO];
    if (success) *success = [out containsString:@"SUPERVISION_OK"];
    return out;
}

+ (BOOL)isSupervised {
    NSString *tmp = [self pullPlist:kCloudPlist toName:@"ccd_read.plist"];
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:tmp];
    id v = [d objectForKey:@"IsSupervised"];
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    return NO;
}

#pragma mark - 90 天延迟（直接写 UserSettings.plist，等价插件 Step3）

+ (NSString *)writeDelayDays:(int)days {
    NSString *tmp = [self pullPlist:kUserSettings toName:@"usersettings.plist"];
    NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:tmp];
    NSMutableDictionary *root = [NSMutableDictionary dictionaryWithDictionary:(old ?: [NSDictionary dictionary])];

    NSDictionary *rvOld = [root objectForKey:@"restrictedValue"];
    NSMutableDictionary *rv = [NSMutableDictionary dictionaryWithDictionary:
                               ([rvOld isKindOfClass:[NSDictionary class]] ? rvOld : [NSDictionary dictionary])];
    NSDictionary *delayOld = [rv objectForKey:@"enforcedSoftwareUpdateDelay"];
    NSMutableDictionary *delay = [NSMutableDictionary dictionaryWithDictionary:
                                  ([delayOld isKindOfClass:[NSDictionary class]] ? delayOld : [NSDictionary dictionary])];
    [delay setObject:[NSNumber numberWithInt:days] forKey:@"value"];
    [rv setObject:delay forKey:@"enforcedSoftwareUpdateDelay"];
    [root setObject:rv forKey:@"restrictedValue"];

    BOOL wrote = [root writeToFile:tmp atomically:YES];
    if (!wrote) return @"WRITE_TMP_FAIL";
    NSString *out = [self pushPlist:tmp toPath:kUserSettings];
    if ([out containsString:@"OK"]) return @"DELAY_OK";
    return [NSString stringWithFormat:@"DELAY_FAIL\n%@", out];
}

#pragma mark - 内置 ASUP

+ (NSString *)installBuiltinASUPResult:(BOOL *)success {
    NSString *tmp = [[self workDir] stringByAppendingPathComponent:@"builtin_asup.plist"];
    BOOL wrote = [kBuiltinASUP writeToFile:tmp atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (!wrote) {
        if (success) *success = NO;
        return @"WRITE_BUILTIN_FAIL";
    }
    NSString *out = [self installPlistAtPath:tmp result:success];
    return out;
}

+ (NSString *)installPlistAtPath:(NSString *)srcPath result:(BOOL *)success {
    NSString *out = [self rootInstall:srcPath to:kManagedFile];
    if (success) *success = [out containsString:@"OK"];
    return out;
}

+ (NSString *)removeManagedPlistResult:(BOOL *)success {
    NSString *out = [self rootRemove:kManagedFile];
    if (success) *success = [out containsString:@"OK"];
    return out;
}

#pragma mark - 一键 / 还原

+ (NSString *)applyAllResult:(BOOL *)success {
    NSMutableString *log = [NSMutableString string];
    BOOL ok1 = NO, ok2 = NO, ok3 = NO;

    NSString *a = [self enableSupervisionResult:&ok1];
    [log appendFormat:@"① 开启监督: %@\n%@\n", ok1 ? @"成功" : @"失败", a];

    NSString *b = [self writeDelayDays:90];
    ok2 = [b containsString:@"DELAY_OK"];
    [log appendFormat:@"② 90 天延迟: %@\n%@\n", ok2 ? @"成功" : @"失败", b];

    NSString *c = [self installBuiltinASUPResult:&ok3];
    [log appendFormat:@"③ AlternateSU: %@\n%@\n", ok3 ? @"成功" : @"失败", c];

    [self rootKill:@"profiled"];
    [self rootKill:@"Preferences"];
    [self rootKill:@"mobileassetd"];

    BOOL all = ok1 && ok2 && ok3;
    [log appendFormat:@"\n结果: %@\n建议重启手机后到 设置→通用→软件更新 查看", all ? @"全部完成" : @"部分失败（见上方）"];
    if (success) *success = all;
    return log;
}

+ (NSString *)revertAllResult:(BOOL *)success {
    NSMutableString *log = [NSMutableString string];
    BOOL ok1 = NO, ok2 = NO, ok3 = NO;

    NSString *a = [self disableSupervisionResult:&ok1];
    [log appendFormat:@"① 关闭监督: %@\n%@\n", ok1 ? @"成功" : @"失败", a];

    NSString *b = [self writeDelayDays:0];
    ok2 = [b containsString:@"DELAY_OK"];
    [log appendFormat:@"② 延迟归零: %@\n%@\n", ok2 ? @"成功" : @"失败", b];

    NSString *c = [self removeManagedPlistResult:&ok3];
    [log appendFormat:@"③ 删除 ASUP: %@\n%@\n", ok3 ? @"成功" : @"失败", c];

    [self rootKill:@"profiled"];
    [self rootKill:@"Preferences"];
    BOOL all = ok1 && ok2 && ok3;
    [log appendFormat:@"\n结果: %@", all ? @"已全部还原" : @"部分失败（见上方）"];
    if (success) *success = all;
    return log;
}

#pragma mark - 状态

+ (NSString *)statusText {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:kManagedFile]) {
        return @"ASUP plist 不存在（尚未配置）";
    }
    NSDictionary *attr = [fm attributesOfItemAtPath:kManagedFile error:nil];
    NSString *owner = attr[NSFileOwnerAccountName] ?: @"?";
    NSString *group = attr[NSFileGroupOwnerAccountName] ?: @"?";
    NSNumber *mode = attr[NSFilePosixPermissions];
    NSNumber *size = attr[NSFileSize];
    return [NSString stringWithFormat:@"ASUP 已安装 · %@:%@ · %04o · %llu 字节",
            owner, group, [mode unsignedShortValue], [size unsignedLongLongValue]];
}

+ (NSString *)fullStatusText {
    BOOL sup = [self isSupervised];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL asup = [fm fileExistsAtPath:kManagedFile];

    // 用 Foundation 读延迟值，不依赖 plutil/PlistBuddy
    NSString *tmp = [self pullPlist:kUserSettings toName:@"usersettings_read.plist"];
    NSDictionary *us = [NSDictionary dictionaryWithContentsOfFile:tmp];
    NSString *dv = @"未设置";
    NSDictionary *rv = [us objectForKey:@"restrictedValue"];
    if ([rv isKindOfClass:[NSDictionary class]]) {
        NSDictionary *delay = [rv objectForKey:@"enforcedSoftwareUpdateDelay"];
        if ([delay isKindOfClass:[NSDictionary class]]) {
            id v = [delay objectForKey:@"value"];
            if (v) dv = [NSString stringWithFormat:@"%@", v];
        }
    }
    if ([dv isEqualToString:@"未设置"]) {
        id top = [us objectForKey:@"enforcedSoftwareUpdateDelay"];
        if (top) dv = [NSString stringWithFormat:@"%@", top];
    }

    NSString *perm = @"未安装";
    if (asup) {
        NSDictionary *attr = [fm attributesOfItemAtPath:kManagedFile error:nil];
        NSString *owner = attr[NSFileOwnerAccountName] ?: @"?";
        NSString *group = attr[NSFileGroupOwnerAccountName] ?: @"?";
        NSNumber *mode = attr[NSFilePosixPermissions];
        perm = [NSString stringWithFormat:@"已安装 (%@:%@ %04o)", owner, group, [mode unsignedShortValue]];
    }
    return [NSString stringWithFormat:
        @"监督: %@\n90 天延迟: %@\nASUP: %@",
        sup ? @"已开启" : @"未开启", dv, perm];
}

#pragma mark - root helper 模式（被 persona override 拉起时执行，uid 0）

+ (int)runRootHelperMain:(NSArray *)argv {
    if (argv.count < 3) return 2;
    NSString *op = [argv objectAtIndex:2];
    NSFileManager *fm = [NSFileManager defaultManager];

    if ([op isEqualToString:@"pull"] && argv.count >= 5) {
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        [fm removeItemAtPath:dst error:nil];
        if (![fm copyItemAtPath:src toPath:dst error:nil]) {
            fprintf(stderr, "copy %s -> %s 失败\n", [src UTF8String], [dst UTF8String]);
            return 3;
        }
        chmod([dst fileSystemRepresentation], 0666);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"push"] && argv.count >= 5) {
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        [fm removeItemAtPath:dst error:nil];
        if (![fm copyItemAtPath:src toPath:dst error:nil]) {
            fprintf(stderr, "copy %s -> %s 失败\n", [src UTF8String], [dst UTF8String]);
            return 3;
        }
        chown([dst fileSystemRepresentation], 0, 0);
        chmod([dst fileSystemRepresentation], 0644);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"install"] && argv.count >= 5) {
        NSString *src = [argv objectAtIndex:3];
        NSString *dst = [argv objectAtIndex:4];
        NSString *parent = [dst stringByDeletingLastPathComponent];
        if (![fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:nil]) {
            fprintf(stderr, "mkdir %s 失败\n", [parent UTF8String]);
            return 4;
        }
        chown([parent fileSystemRepresentation], 0, 0);
        chmod([parent fileSystemRepresentation], 0755);
        [fm removeItemAtPath:dst error:nil];
        if (![fm copyItemAtPath:src toPath:dst error:nil]) {
            fprintf(stderr, "copy %s -> %s 失败\n", [src UTF8String], [dst UTF8String]);
            return 5;
        }
        chown([dst fileSystemRepresentation], 0, 0);
        chmod([dst fileSystemRepresentation], 0644);
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"remove"] && argv.count >= 4) {
        NSString *path = [argv objectAtIndex:3];
        [fm removeItemAtPath:path error:nil];
        printf("OK\n");
        return 0;
    }

    if ([op isEqualToString:@"kill"] && argv.count >= 4) {
        NSString *name = [argv objectAtIndex:3];
        int killed = killProcessesNamed([name UTF8String]);
        printf("OK killed=%d\n", killed);
        return 0;
    }

    if ([op isEqualToString:@"whoami"]) {
        printf("uid=%d gid=%d\n", getuid(), getgid());
        return 0;
    }

    fprintf(stderr, "未知操作 %s\n", [op UTF8String]);
    return 6;
}

#pragma mark - 内置延迟描述文件（可选，供 Safari 安装）

+ (NSString *)delayProfileXML {
    return @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\"><dict>\n"
    "  <key>PayloadContent</key><array><dict>\n"
    "    <key>PayloadType</key><string>com.apple.applicationaccess</string>\n"
    "    <key>PayloadIdentifier</key><string>com.xiaowang.delay90</string>\n"
    "    <key>PayloadUUID</key><string>6A1C0E42-7B3D-4E8F-9A21-5C8D3F70B1E4</string>\n"
    "    <key>PayloadVersion</key><integer>1</integer>\n"
    "    <key>enforcedSoftwareUpdateDelay</key><integer>90</integer>\n"
    "    <key>forceDelayedSoftwareUpdates</key><true/>\n"
    "  </dict></array>\n"
    "  <key>PayloadType</key><string>Configuration</string>\n"
    "  <key>PayloadIdentifier</key><string>com.xiaowang.delay90.profile</string>\n"
    "  <key>PayloadUUID</key><string>B2D4F6A8-1C3E-5A7B-9D0F-2E4C6A8B0D12</string>\n"
    "  <key>PayloadVersion</key><integer>1</integer>\n"
    "  <key>PayloadDisplayName</key><string>小旺数码 · 90 天延迟</string>\n"
    "  <key>PayloadOrganization</key><string>小旺数码</string>\n"
    "</dict></plist>";
}

@end
