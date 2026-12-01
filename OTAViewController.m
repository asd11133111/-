#import "OTAViewController.h"
#import "OTAHTTPServer.h"
#import "OTARootHelper.h"
#import "OTALicense.h"
#import <QuartzCore/QuartzCore.h>

@interface OTAViewController () <UITextFieldDelegate>
@property (nonatomic, strong) OTAHTTPServer *server;
@property (nonatomic, strong) UILabel *addrLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UIView *activationView;
@property (nonatomic, strong) UILabel *activationHint;
@property (nonatomic, strong) UITextField *codeField;
@property (nonatomic, assign) BOOL mainStarted;
@property (nonatomic, assign) BOOL serverOK;
@property (nonatomic, strong) NSString *serverError;
@end

@implementation OTAViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"小旺数码";
    self.view.backgroundColor = [UIColor whiteColor];

    // 服务始终监听（方便电脑端查询机器码/激活状态），但所有写接口在
    // OTAHTTPServer 里统一校验激活状态，未激活时一律拒绝。
    [self startServer];

    if ([OTALicense isActivated]) {
        [self startMain];
    } else {
        [self showActivationUI];
    }
}

// 独立启动 HTTP 服务，供主界面与激活页共用
- (void)startServer {
    self.server = [[OTAHTTPServer alloc] init];
    __unsafe_unretained typeof(self) wf = self;
    self.server.onLog = ^(NSString *line) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [wf appendLog:line];
        });
    };
    NSError *err = nil;
    self.serverOK = [self.server startOnPort:9488 error:&err];
    self.serverError = err.localizedDescription ?: @"未知错误";
}

#pragma mark - 激活界面（未激活时全屏覆盖，不启动服务）

- (void)showActivationUI {
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;

    UIView *root = [[UIView alloc] initWithFrame:self.view.bounds];
    root.backgroundColor = [UIColor whiteColor];
    root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:root];
    self.activationView = root;

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:root.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scroll.contentSize = CGSizeMake(W, MAX(H, 580));
    [root addSubview:scroll];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    [scroll addGestureRecognizer:tap];

    CGFloat y = 36;

    UILabel *brand = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 38)];
    brand.text = @"小旺数码";
    brand.font = [UIFont boldSystemFontOfSize:30];
    brand.textColor = [UIColor colorWithRed:0.11 green:0.34 blue:0.72 alpha:1];
    brand.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:brand];
    y += 42;

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 22)];
    sub.text = @"iOS 14 延迟升级助手 · 需激活后使用";
    sub.font = [UIFont systemFontOfSize:13];
    sub.textColor = [UIColor grayColor];
    sub.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:sub];
    y += 34;

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(20, y, W - 40, 262)];
    card.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];
    card.layer.cornerRadius = 12;
    card.clipsToBounds = YES;
    [scroll addSubview:card];

    CGFloat cy = 14;
    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(16, cy, W - 72, 34)];
    tip.text = @"本软件为「小旺数码」专用工具\n首次使用需凭本机机器码获取激活码";
    tip.numberOfLines = 2;
    tip.font = [UIFont systemFontOfSize:12];
    tip.textColor = [UIColor darkGrayColor];
    tip.textAlignment = NSTextAlignmentCenter;
    [card addSubview:tip];
    cy += 40;

    UILabel *mcTitle = [[UILabel alloc] initWithFrame:CGRectMake(16, cy, W - 72, 18)];
    mcTitle.text = @"本机机器码";
    mcTitle.font = [UIFont systemFontOfSize:11];
    mcTitle.textColor = [UIColor grayColor];
    mcTitle.textAlignment = NSTextAlignmentCenter;
    [card addSubview:mcTitle];
    cy += 20;

    UILabel *mc = [[UILabel alloc] initWithFrame:CGRectMake(16, cy, W - 72, 28)];
    mc.text = [OTALicense machineCode];
    mc.font = [UIFont fontWithName:@"Courier-Bold" size:20] ?: [UIFont boldSystemFontOfSize:20];
    mc.textAlignment = NSTextAlignmentCenter;
    mc.textColor = [UIColor colorWithRed:0.11 green:0.34 blue:0.72 alpha:1];
    [card addSubview:mc];
    cy += 30;

    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyBtn.frame = CGRectMake((W - 40) / 2 - 70, cy, 140, 28);
    [copyBtn setTitle:@"复制机器码" forState:UIControlStateNormal];
    copyBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [copyBtn addTarget:self action:@selector(copyMachine) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:copyBtn];
    cy += 36;

    self.codeField = [[UITextField alloc] initWithFrame:CGRectMake(16, cy, W - 72, 38)];
    self.codeField.placeholder = @"请输入激活码（XW-XXXX-XXXX-XXXX）";
    self.codeField.font = [UIFont systemFontOfSize:13];
    self.codeField.textAlignment = NSTextAlignmentCenter;
    self.codeField.borderStyle = UITextBorderStyleRoundedRect;
    self.codeField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    self.codeField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.codeField.returnKeyType = UIReturnKeyDone;
    self.codeField.delegate = self;
    [card addSubview:self.codeField];
    cy += 44;

    UIButton *activateBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    activateBtn.frame = CGRectMake(16, cy, W - 72, 40);
    [activateBtn setTitle:@"立即激活" forState:UIControlStateNormal];
    activateBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    activateBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.55 blue:0.25 alpha:1];
    [activateBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    activateBtn.layer.cornerRadius = 8;
    [activateBtn addTarget:self action:@selector(doActivate) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:activateBtn];
    cy += 46;

    self.activationHint = [[UILabel alloc] initWithFrame:CGRectMake(16, cy, W - 72, 32)];
    self.activationHint.numberOfLines = 2;
    self.activationHint.font = [UIFont systemFontOfSize:11];
    self.activationHint.textColor = [UIColor colorWithRed:0.85 green:0.20 blue:0.20 alpha:1];
    self.activationHint.textAlignment = NSTextAlignmentCenter;
    self.activationHint.text = @"把机器码发给库克远房老表获取激活码";
    [card addSubview:self.activationHint];

    y += 276;

    UILabel *contact = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 20)];
    contact.text = @"获取激活码 / 售后请联系";
    contact.font = [UIFont systemFontOfSize:12];
    contact.textColor = [UIColor grayColor];
    contact.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:contact];
    y += 22;

    UILabel *who = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 30)];
    who.text = @"库克远房老表";
    who.font = [UIFont boldSystemFontOfSize:20];
    who.textColor = [UIColor colorWithRed:0.11 green:0.34 blue:0.72 alpha:1];
    who.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:who];
    y += 34;

    UILabel *wx = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 24)];
    wx.text = @"微信号 13319551049";
    wx.font = [UIFont systemFontOfSize:16];
    wx.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:wx];
    y += 28;

    UIButton *wxBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    wxBtn.frame = CGRectMake((W - 140) / 2, y, 140, 30);
    [wxBtn setTitle:@"复制微信号" forState:UIControlStateNormal];
    wxBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [wxBtn addTarget:self action:@selector(copyWechat) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:wxBtn];
    y += 40;

    UILabel *footer = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 20)];
    footer.text = @"小旺数码 · 一机一码，激活后本机永久可用";
    footer.font = [UIFont systemFontOfSize:10];
    footer.textColor = [UIColor lightGrayColor];
    footer.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:footer];
}

- (void)dismissKeyboard {
    [self.codeField resignFirstResponder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [self doActivate];
    return YES;
}

- (void)copyMachine {
    [UIPasteboard generalPasteboard].string = [OTALicense machineCode];
    self.activationHint.text = @"已复制机器码，发给库克远房老表即可";
}

- (void)copyWechat {
    [UIPasteboard generalPasteboard].string = @"13319551049";
    self.activationHint.text = @"微信号已复制：13319551049";
}

- (void)doActivate {
    [self.codeField resignFirstResponder];
    NSString *code = self.codeField.text ?: @"";
    if ([OTALicense activateWithCode:code]) {
        self.activationHint.text = @"激活成功，正在进入主界面...";
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self.activationView removeFromSuperview];
            self.activationView = nil;
            [self startMain];
        });
    } else {
        self.activationHint.text = @"激活码无效：请核对机器码，重新联系库克远房老表";
        self.codeField.text = @"";
    }
}

#pragma mark - 主界面（仅激活后构建，未激活时不启动 HTTP 服务）

- (void)startMain {
    if (self.mainStarted) return;
    self.mainStarted = YES;

    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat y = 84;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 26)];
    title.text = @"小旺数码 · 延迟 OTA 一键配置";
    title.font = [UIFont boldSystemFontOfSize:17];
    title.textColor = [UIColor colorWithRed:0.11 green:0.34 blue:0.72 alpha:1];
    title.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:title];
    y += 30;

    self.addrLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 34)];
    self.addrLabel.numberOfLines = 0;
    self.addrLabel.font = [UIFont systemFontOfSize:11];
    self.addrLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.addrLabel];
    y += 38;

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 60)];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.font = [UIFont systemFontOfSize:12];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.backgroundColor = [UIColor colorWithWhite:0.95 alpha:1];
    self.statusLabel.layer.cornerRadius = 6;
    self.statusLabel.clipsToBounds = YES;
    [self.view addSubview:self.statusLabel];
    y += 68;

    UIButton *applyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    applyBtn.frame = CGRectMake(20, y, W - 40, 48);
    [applyBtn setTitle:@"① 一键配置（监督 + 90 天 + ASUP）" forState:UIControlStateNormal];
    applyBtn.titleLabel.font = [UIFont systemFontOfSize:15];
    applyBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.55 blue:0.25 alpha:1];
    [applyBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    applyBtn.layer.cornerRadius = 8;
    [applyBtn addTarget:self action:@selector(applyAll) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:applyBtn];
    y += 56;

    CGFloat halfW = (W - 50) / 2;
    UIButton *profileBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    profileBtn.frame = CGRectMake(20, y, halfW, 42);
    [profileBtn setTitle:@"② 装延迟描述文件" forState:UIControlStateNormal];
    profileBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [profileBtn addTarget:self action:@selector(installProfile) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:profileBtn];

    UIButton *respringBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    respringBtn.frame = CGRectMake(30 + halfW, y, halfW, 42);
    [respringBtn setTitle:@"③ 重启生效" forState:UIControlStateNormal];
    respringBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [respringBtn addTarget:self action:@selector(respring) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:respringBtn];
    y += 48;

    UIButton *checkBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    checkBtn.frame = CGRectMake(20, y, halfW, 40);
    [checkBtn setTitle:@"刷新状态" forState:UIControlStateNormal];
    checkBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [checkBtn addTarget:self action:@selector(refreshStatus) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:checkBtn];

    UIButton *revertBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    revertBtn.frame = CGRectMake(30 + halfW, y, halfW, 40);
    [revertBtn setTitle:@"全部还原" forState:UIControlStateNormal];
    revertBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [revertBtn setTitleColor:[UIColor redColor] forState:UIControlStateNormal];
    [revertBtn addTarget:self action:@selector(revertAll) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:revertBtn];
    y += 48;

    CGFloat logH = H - y - 36;
    if (logH < 120) logH = 120;
    self.logView = [[UITextView alloc] initWithFrame:CGRectMake(20, y, W - 40, logH)];
    self.logView.editable = NO;
    self.logView.font = [UIFont systemFontOfSize:11];
    self.logView.backgroundColor = [UIColor colorWithWhite:0.94 alpha:1];
    self.logView.layer.cornerRadius = 8;
    [self.view addSubview:self.logView];

    UILabel *footer = [[UILabel alloc] initWithFrame:CGRectMake(20, H - 28, W - 40, 18)];
    footer.text = @"小旺数码 · 库克远房老表 · 微信号 13319551049";
    footer.font = [UIFont systemFontOfSize:10];
    footer.textColor = [UIColor grayColor];
    footer.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:footer];

    if (self.serverOK) {
        self.addrLabel.text = [NSString stringWithFormat:@"服务已启动 · http://%@:%d · 请保持前台",
                               [self.server localIP], [self.server boundPort]];
        [self appendLog:[NSString stringWithFormat:@"监听 %@:%d", [self.server localIP], [self.server boundPort]]];
        [self appendLog:@"已激活 · 小旺数码专用版"];
        [self appendLog:@"两个配置文件已内置，无需电脑、无需 Filza"];
    } else {
        self.addrLabel.text = [NSString stringWithFormat:@"服务启动失败：%@", self.serverError];
    }
    [self refreshStatus];
}

- (void)appendLog:(NSString *)line {
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm:ss";
    NSString *ts = [fmt stringFromDate:[NSDate date]];
    self.logView.text = [NSString stringWithFormat:@"[%@] %@\n%@", ts, line, self.logView.text ?: @""];
}

// 双保险：即使激活状态被清除，主界面按钮也不再执行写操作
- (BOOL)ensureActivated {
    if ([OTALicense isActivated]) return YES;
    [self appendLog:@"未激活：请重启 App 输入激活码"];
    return NO;
}

- (void)refreshStatus {
    self.statusLabel.text = [OTARootHelper fullStatusText];
}

- (void)applyAll {
    if (![self ensureActivated]) return;
    [self appendLog:@"开始一键配置..."];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = NO;
        NSString *out = [OTARootHelper applyAllResult:&ok];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self appendLog:ok ? @"一键配置完成" : @"一键配置有失败项"];
            [self appendLog:out];
            [self refreshStatus];
        });
    });
}

- (void)revertAll {
    if (![self ensureActivated]) return;
    [self appendLog:@"开始全部还原..."];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = NO;
        NSString *out = [OTARootHelper revertAllResult:&ok];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self appendLog:ok ? @"已全部还原" : @"还原有失败项"];
            [self appendLog:out];
            [self refreshStatus];
        });
    });
}

- (void)installProfile {
    if (![self ensureActivated]) return;
    NSURL *url = [NSURL URLWithString:@"http://127.0.0.1:9488/delay.mobileconfig"];
    UIApplication *app = [UIApplication sharedApplication];
    if ([app respondsToSelector:@selector(openURL:options:completionHandler:)]) {
        [app openURL:url options:[NSDictionary dictionary] completionHandler:^(BOOL ok) {
            [self appendLog:ok ? @"已跳转安装描述文件：设置→已下载描述文件→安装" : @"无法打开描述文件链接"];
        }];
    } else {
        [app performSelector:@selector(openURL:) withObject:url];
        [self appendLog:@"已跳转安装描述文件：设置→已下载描述文件→安装"];
    }
}

- (void)respring {
    if (![self ensureActivated]) return;
    [self appendLog:@"正在重启 SpringBoard..."];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // iOS 上没有 killall 命令，改用 root helper 按进程名发送 SIGKILL
        NSString *out = [OTARootHelper killProcess:@"SpringBoard"];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self appendLog:[NSString stringWithFormat:@"重启指令: %@", out]];
        });
    });
}

@end
