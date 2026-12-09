#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <Accelerate/Accelerate.h>

#define BARS 32
#define FFT_N 1024

// ---------- Visualizer ----------
@interface VizView : UIView
@property (nonatomic) float *levels; // BARS floats, owned by the controller
@end
@implementation VizView
- (void)drawRect:(CGRect)r {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGFloat w = self.bounds.size.width / BARS, h = self.bounds.size.height;
    for (int i = 0; i < BARS; i++) {
        CGFloat v = self.levels ? self.levels[i] : 0, bh = MAX(2, v * h);
        CGContextSetFillColorWithColor(c, [UIColor colorWithHue:0.55 + 0.3 * i / BARS saturation:0.8 brightness:1 alpha:1].CGColor);
        CGContextFillRect(c, CGRectMake(i * w + 1, h - bh, w - 2, bh));
    }
}
@end

// ---------- Player screen ----------
@interface PlayerVC : UIViewController <UITableViewDataSource, UITableViewDelegate> {
    AVAudioEngine *_engine; AVAudioPlayerNode *_node; AVAudioFile *_file;
    NSMutableArray<NSString *> *_files; NSInteger _index, _gen;
    AVAudioFramePosition _startFrame; double _sr; BOOL _dragging, _loaded;
    FFTSetup _fft; float _re[FFT_N / 2], _im[FFT_N / 2], _levels[BARS];
    VizView *_viz; UILabel *_title, *_time; UISlider *_slider; UITableView *_table;
    UIButton *_prev, *_play, *_next; CADisplayLink *_link;
}
@end

@implementation PlayerVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _files = [NSMutableArray array]; _index = -1; _sr = 44100;
    _fft = vDSP_create_fftsetup(10, kFFTRadix2);

    _viz = [VizView new]; _viz.levels = _levels; _viz.backgroundColor = UIColor.clearColor; [self.view addSubview:_viz];
    _title = [UILabel new]; _title.textColor = UIColor.whiteColor; _title.textAlignment = NSTextAlignmentCenter;
    _title.text = @"Pick a track"; [self.view addSubview:_title];
    _time = [UILabel new]; _time.textColor = UIColor.lightGrayColor; _time.textAlignment = NSTextAlignmentCenter;
    _time.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular]; _time.text = @"0:00 / 0:00";
    [self.view addSubview:_time];
    _slider = [UISlider new];
    [_slider addTarget:self action:@selector(dragStart) forControlEvents:UIControlEventTouchDown];
    [_slider addTarget:self action:@selector(dragEnd) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [self.view addSubview:_slider];
    _prev = [self button:@"⏮" action:@selector(prevTrack)];
    _play = [self button:@"▶︎" action:@selector(toggle)];
    _next = [self button:@"⏭" action:@selector(nextTrack)];
    _table = [UITableView new]; _table.backgroundColor = UIColor.blackColor; _table.separatorColor = [UIColor colorWithWhite:0.2 alpha:1];
    _table.dataSource = self; _table.delegate = self; [self.view addSubview:_table];

    [self scan];
    [self setupAudio];
    [self setupRemote];
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (UIButton *)button:(NSString *)t action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal]; b.titleLabel.font = [UIFont systemFontOfSize:34];
    b.tintColor = UIColor.whiteColor; [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:b]; return b;
}

- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat W = self.view.bounds.size.width, y = self.view.safeAreaInsets.top + 10;
    _viz.frame = CGRectMake(16, y, W - 32, 140); y += 150;
    _title.frame = CGRectMake(16, y, W - 32, 24); y += 28;
    _slider.frame = CGRectMake(20, y, W - 40, 30); y += 32;
    _time.frame = CGRectMake(16, y, W - 32, 18); y += 24;
    _prev.frame = CGRectMake(W / 2 - 130, y, 80, 50);
    _play.frame = CGRectMake(W / 2 - 40, y, 80, 50);
    _next.frame = CGRectMake(W / 2 + 50, y, 80, 50); y += 60;
    _table.frame = CGRectMake(0, y, W, self.view.bounds.size.height - y);
}

// ---------- Files ----------
- (void)scan {
    NSSet *ext = [NSSet setWithArray:@[@"mp3", @"m4a", @"aac", @"wav", @"aif", @"aiff", @"caf", @"flac"]];
    for (NSString *dir in @[@"/var/mobile/Media/Music", @"/var/mobile/Media/Downloads", @"/var/mobile/Documents"]) {
        for (NSString *rel in [NSFileManager.defaultManager enumeratorAtPath:dir]) {
            if ([ext containsObject:rel.pathExtension.lowercaseString])
                [_files addObject:[dir stringByAppendingPathComponent:rel]];
        }
    }
    [_files sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return _files.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c = [t dequeueReusableCellWithIdentifier:@"c"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"c"];
    c.backgroundColor = UIColor.blackColor;
    c.textLabel.text = _files[p.row].lastPathComponent.stringByDeletingPathExtension;
    c.textLabel.textColor = p.row == _index ? [UIColor colorWithHue:0.55 saturation:0.8 brightness:1 alpha:1] : UIColor.whiteColor;
    return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p { [self playIndex:p.row]; }

// ---------- Audio ----------
- (void)setupAudio {
    AVAudioSession *s = AVAudioSession.sharedInstance;
    [s setCategory:AVAudioSessionCategoryPlayback error:nil]; [s setActive:YES error:nil];
    _engine = [AVAudioEngine new]; _node = [AVAudioPlayerNode new];
    [_engine attachNode:_node];
    __weak PlayerVC *ws = self;
    [_engine.mainMixerNode installTapOnBus:0 bufferSize:FFT_N format:nil block:^(AVAudioPCMBuffer *b, AVAudioTime *t) {
        [ws analyze:b];
    }];
}

- (void)analyze:(AVAudioPCMBuffer *)b {
    if (b.frameLength < FFT_N || !b.floatChannelData) return;
    float win[FFT_N], buf[FFT_N], mag[FFT_N / 2];
    vDSP_hann_window(win, FFT_N, vDSP_HANN_NORM);
    vDSP_vmul(b.floatChannelData[0], 1, win, 1, buf, 1, FFT_N);
    DSPSplitComplex sc = { _re, _im };
    vDSP_ctoz((DSPComplex *)buf, 2, &sc, 1, FFT_N / 2);
    vDSP_fft_zrip(_fft, &sc, 1, 10, kFFTDirection_Forward);
    vDSP_zvabs(&sc, 1, mag, 1, FFT_N / 2);
    for (int i = 0; i < BARS; i++) {
        int a = (int)powf(FFT_N / 2, (float)i / BARS), e = MAX(a + 1, (int)powf(FFT_N / 2, (float)(i + 1) / BARS));
        float sum = 0; for (int k = a; k < e && k < FFT_N / 2; k++) sum += mag[k];
        float db = 20 * log10f(sum / (e - a) / FFT_N + 1e-6f);
        float v = fminf(1, fmaxf(0, (db + 80) / 80));
        _levels[i] = fmaxf(v, _levels[i] * 0.85f);
    }
}

- (void)playIndex:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)_files.count) return;
    NSError *e = nil;
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:_files[i]] error:&e];
    if (!f) { _title.text = @"Can't open file"; return; }
    _gen++; [_node stop]; [_engine stop];
    _index = i; _file = f; _sr = f.processingFormat.sampleRate; _loaded = YES;
    [_engine disconnectNodeOutput:_node];
    [_engine connect:_node to:_engine.mainMixerNode format:f.processingFormat];
    [_engine startAndReturnError:nil];
    _title.text = _files[i].lastPathComponent.stringByDeletingPathExtension;
    [self startAt:0];
    [_table reloadData];
}

- (void)startAt:(AVAudioFramePosition)frame {
    NSInteger g = ++_gen; [_node stop];
    _startFrame = frame;
    AVAudioFrameCount n = (AVAudioFrameCount)(_file.length - frame);
    [_node scheduleSegment:_file startingFrame:frame frameCount:n atTime:nil completionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{ if (g == self->_gen) [self nextTrack]; });
    }];
    [_node play];
    [_play setTitle:@"⏸" forState:UIControlStateNormal];
    [self updateNowPlaying];
}

- (double)current {
    AVAudioTime *t = _node.lastRenderTime, *p = t ? [_node playerTimeForNodeTime:t] : nil;
    return p ? (_startFrame + p.sampleTime) / _sr : _startFrame / _sr;
}
- (double)duration { return _loaded ? _file.length / _sr : 0; }

- (void)toggle {
    if (!_loaded) { [self playIndex:MAX(_index, 0)]; return; }
    if (_node.isPlaying) { [_node pause]; [_play setTitle:@"▶︎" forState:UIControlStateNormal]; }
    else { if (!_engine.isRunning) [_engine startAndReturnError:nil]; [_node play]; [_play setTitle:@"⏸" forState:UIControlStateNormal]; }
    [self updateNowPlaying];
}
- (void)nextTrack { if (_files.count) [self playIndex:(_index + 1) % _files.count]; }
- (void)prevTrack {
    if (!_files.count) return;
    if ([self current] > 3) [self startAt:0]; else [self playIndex:(_index - 1 + _files.count) % _files.count];
}

- (void)dragStart { _dragging = YES; }
- (void)dragEnd {
    _dragging = NO; if (!_loaded) return;
    BOOL was = _node.isPlaying;
    [self startAt:(AVAudioFramePosition)(_slider.value * _file.length)];
    if (!was) [self toggle];
}

// ---------- UI tick ----------
static NSString *fmt(double s) { int t = (int)s; return [NSString stringWithFormat:@"%d:%02d", t / 60, t % 60]; }
- (void)tick {
    if (!_node.isPlaying) for (int i = 0; i < BARS; i++) _levels[i] *= 0.9f;
    [_viz setNeedsDisplay];
    if (!_loaded) return;
    double c = MIN([self current], [self duration]);
    if (!_dragging) _slider.value = [self duration] ? c / [self duration] : 0;
    _time.text = [NSString stringWithFormat:@"%@ / %@", fmt(_dragging ? _slider.value * [self duration] : c), fmt([self duration])];
}

// ---------- Lock screen / headset controls ----------
- (void)setupRemote {
    MPRemoteCommandCenter *rc = MPRemoteCommandCenter.sharedCommandCenter;
    __weak PlayerVC *ws = self;
    [rc.playCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { PlayerVC *s = ws; if (s && !s->_node.isPlaying) [s toggle]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.pauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { PlayerVC *s = ws; if (s && s->_node.isPlaying) [s toggle]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.togglePlayPauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { [ws toggle]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.nextTrackCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { [ws nextTrack]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.previousTrackCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { [ws prevTrack]; return MPRemoteCommandHandlerStatusSuccess; }];
}
- (void)updateNowPlaying {
    if (!_loaded) return;
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: _title.text ?: @"",
        MPMediaItemPropertyPlaybackDuration: @([self duration]),
        MPNowPlayingInfoPropertyElapsedPlaybackTime: @([self current]),
        MPNowPlayingInfoPropertyPlaybackRate: @(_node.isPlaying ? 1.0 : 0.0) };
}
@end

// ---------- App ----------
@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [PlayerVC new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class)); }
}
