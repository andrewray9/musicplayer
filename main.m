#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>

#define WAVE_BARS 64
#define PL [Player shared]

static NSString *const kTrackChanged = @"JBTrackChanged";
static NSString *const kStateChanged = @"JBStateChanged";
static NSString *const kWaveReady = @"JBWaveReady";
static NSString *const kLibraryReady = @"JBLibraryReady";

// ---------- Helpers ----------
static NSString *fmtTime(double s) {
    if (!isfinite(s) || s < 0) s = 0;
    int t = (int)s; return [NSString stringWithFormat:@"%02d:%02d", t / 60, t % 60];
}

static UIImage *scaledImage(UIImage *img, CGFloat side) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(side, side), YES, 2);
    CGSize s = img.size; CGFloat k = MAX(side / s.width, side / s.height);
    CGSize d = CGSizeMake(s.width * k, s.height * k);
    [img drawInRect:CGRectMake((side - d.width) / 2, (side - d.height) / 2, d.width, d.height)];
    UIImage *o = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext(); return o;
}

static UIImage *placeholderThumb(void) {
    static UIImage *img;
    if (!img) {
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(50, 50), YES, 2);
        [[UIColor colorWithWhite:0.25 alpha:1] setFill]; UIRectFill(CGRectMake(0, 0, 50, 50));
        [@"♪" drawInRect:CGRectMake(0, 8, 50, 40) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:26],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.6 alpha:1],
            NSParagraphStyleAttributeName: ({ NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter; ps; }) }];
        img = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    }
    return img;
}

static UIColor *paletteColor(NSString *key) {
    NSArray *p = @[[UIColor colorWithRed:0.91 green:0.09 blue:0.25 alpha:1],   // red
                   [UIColor colorWithRed:0.05 green:0.50 blue:0.50 alpha:1],   // teal
                   [UIColor colorWithRed:0.80 green:0.66 blue:0.54 alpha:1]];  // tan
    return p[key.hash % 3];
}

static UIColor *accentFromImage(UIImage *img, NSString *key) {
    if (!img.CGImage) return paletteColor(key);
    enum { N = 16 }; uint8_t px[N * N * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(px, N, N, 8, N * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return paletteColor(key);
    CGContextDrawImage(c, CGRectMake(0, 0, N, N), img.CGImage);
    CGContextRelease(c);
    CGFloat bh = 0, bs = 0, bb = 0, best = -1;
    for (int i = 0; i < N * N; i++) {
        UIColor *col = [UIColor colorWithRed:px[i * 4] / 255.0 green:px[i * 4 + 1] / 255.0 blue:px[i * 4 + 2] / 255.0 alpha:1];
        CGFloat h = 0, s = 0, b = 0, a = 0; [col getHue:&h saturation:&s brightness:&b alpha:&a];
        CGFloat score = s * b * (b > 0.25 ? 1 : 0.2);
        if (score > best) { best = score; bh = h; bs = s; bb = b; }
    }
    return [UIColor colorWithHue:bh saturation:MAX(0.25, MIN(1, bs)) brightness:MAX(0.6, bb) alpha:1];
}

static NSArray *gradientColors(UIColor *a) {
    CGFloat h = 0, s = 0, b = 0, al = 0; [a getHue:&h saturation:&s brightness:&b alpha:&al];
    UIColor *top = [UIColor colorWithHue:h saturation:MIN(1, s * 0.8) brightness:0.30 alpha:1];
    UIColor *bot = [UIColor colorWithWhite:0.17 alpha:1];
    return @[(id)top.CGColor, (id)bot.CGColor];
}

static UIImage *artFromAsset(AVAsset *a) {
    for (AVMetadataItem *it in [AVMetadataItem metadataItemsFromArray:a.commonMetadata filteredByIdentifier:AVMetadataCommonIdentifierArtwork]) {
        NSData *d = it.dataValue; if (!d && [it.value isKindOfClass:NSData.class]) d = (NSData *)it.value;
        UIImage *i = d ? [UIImage imageWithData:d] : nil; if (i) return i;
    }
    return nil;
}

// ---------- Playlist import helpers ----------
static NSString *matchKey(NSString *s) {
    NSString *f = [s stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil] ?: @"";
    return [[f componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet] componentsJoinedByString:@""];
}

static NSArray<NSArray<NSString *> *> *parseCSV(NSString *text) {
    NSMutableArray *rows = [NSMutableArray array], *row = [NSMutableArray array];
    NSMutableString *field = [NSMutableString string]; BOOL quoted = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '"') {
            if (quoted && i + 1 < text.length && [text characterAtIndex:i + 1] == '"') { [field appendString:@"\""]; i++; }
            else quoted = !quoted;
        } else if (!quoted && (c == ',' || c == '\n')) {
            [row addObject:[field copy]]; [field setString:@""];
            if (c == '\n') { [rows addObject:row]; row = [NSMutableArray array]; }
        } else if (c != '\r' && c != 0xFEFF) [field appendFormat:@"%C", c];
    }
    if (field.length || row.count) { [row addObject:[field copy]]; [rows addObject:row]; }
    return rows;
}

static NSString *letterFor(NSString *title) {
    NSString *f = [title stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil].uppercaseString;
    unichar c = f.length ? [f characterAtIndex:0] : '#';
    return (c >= 'A' && c <= 'Z') ? [NSString stringWithFormat:@"%C", c] : @"#";
}

// ---------- Track ----------
@interface Track : NSObject
@property (copy) NSString *path, *title, *artist;
@property (strong) UIImage *thumb;
@property double duration;
- (void)loadMeta; - (UIImage *)fullArt;
@end
@implementation Track
- (NSString *)text:(AVAsset *)a ident:(NSString *)ident {
    return [AVMetadataItem metadataItemsFromArray:a.commonMetadata filteredByIdentifier:ident].firstObject.stringValue;
}
- (void)loadMeta {
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:self.path] options:nil];
    NSString *t = [self text:a ident:AVMetadataCommonIdentifierTitle];
    NSString *ar = [self text:a ident:AVMetadataCommonIdentifierArtist];
    if (t.length) self.title = t;
    self.artist = ar.length ? ar : @"Unknown Artist";
    double d = CMTimeGetSeconds(a.duration); self.duration = isfinite(d) ? d : 0;
    UIImage *art = artFromAsset(a); if (art) self.thumb = scaledImage(art, 50);
}
- (UIImage *)fullArt { return artFromAsset([AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:self.path] options:nil]); }
@end

// ---------- Player (singleton) ----------
@interface Player : NSObject {
    AVAudioEngine *_engine; AVAudioPlayerNode *_node; AVAudioFile *_file;
    NSInteger _gen, _waveGen; AVAudioFramePosition _startFrame; double _sr, _pausedAt; BOOL _loaded;
    AVAudioPlayerNode *_a, *_b, *_old; AVAudioMixerNode *_bus; AVAudioUnitTimePitch *_tp; AVAudioUnitEQ *_eq;
    AVAudioFramePosition _endFrame; double _fadeLen, _fadeDone;
    float _levels[24];
}
@property (nonatomic, strong) NSArray<Track *> *library, *queue;
@property (nonatomic) NSInteger index;
@property (nonatomic) BOOL repeatOn, shuffleOn;
@property (nonatomic, strong) NSMutableSet<NSString *> *favs;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *lists;
- (void)saveLists;
@property (nonatomic) NSInteger added;
@property (nonatomic, strong) NSDate *sleepAt;
@property BOOL visualizing;
- (float)level:(int)i;
- (void)applySound; - (void)enqueue:(Track *)t next:(BOOL)n; - (void)jump:(NSInteger)i;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, strong) UIImage *currentArt;
@property (nonatomic, strong) NSArray<NSNumber *> *wave;
@property (nonatomic, readonly) Track *current;
@property (nonatomic, readonly) BOOL playing;
+ (instancetype)shared;
- (void)scanLibrary;
- (void)playQueue:(NSArray<Track *> *)q index:(NSInteger)i;
- (void)toggle; - (void)next; - (void)prev;
- (void)seekFraction:(double)f;
- (double)currentTime; - (double)duration;
- (BOOL)isFav:(Track *)t; - (void)toggleFav;
@end

@implementation Player
+ (instancetype)shared { static Player *p; static dispatch_once_t o; dispatch_once(&o, ^{ p = [Player new]; }); return p; }

- (instancetype)init {
    self = [super init]; if (!self) return nil;
    _sr = 44100; _index = -1; _queue = @[]; _library = @[]; _accent = paletteColor(@"x");
    _favs = [NSMutableSet setWithArray:[NSUserDefaults.standardUserDefaults arrayForKey:@"favs"] ?: @[]];
    _lists = [NSMutableDictionary dictionaryWithDictionary:[NSUserDefaults.standardUserDefaults dictionaryForKey:@"playlists"] ?: @{}];
    AVAudioSession *s = AVAudioSession.sharedInstance;
    [s setCategory:AVAudioSessionCategoryPlayback error:nil]; [s setActive:YES error:nil];
    _engine = [AVAudioEngine new]; _a = [AVAudioPlayerNode new]; _b = [AVAudioPlayerNode new]; _node = _a;
    _bus = [AVAudioMixerNode new]; _tp = [AVAudioUnitTimePitch new]; _eq = [[AVAudioUnitEQ alloc] initWithNumberOfBands:6];
    for (AVAudioNode *n in @[_a, _b, _bus, _tp, _eq]) [_engine attachNode:n];
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
    [_engine connect:_bus to:_tp format:fmt]; [_engine connect:_tp to:_eq format:fmt]; [_engine connect:_eq to:_engine.mainMixerNode format:fmt];
    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"speed": @1, @"xfSec": @5}];
    [self applySound];
    [_eq installTapOnBus:0 bufferSize:1024 format:nil block:^(AVAudioPCMBuffer *buf, AVAudioTime *when) {
        if (!self.visualizing) return;
        float *x = buf.floatChannelData[0]; int n = MIN(1024, (int)buf.frameLength);
        if (n < 1) return;
        for (int b = 0; b < 24; b++) {   // Goertzel filter: strength of one frequency, 60 Hz to 14 kHz
            double hz = 60 * pow(14000.0 / 60, b / 23.0), k = 2 * cos(2 * M_PI * hz / buf.format.sampleRate), s1 = 0, s2 = 0;
            for (int i = 0; i < n; i++) { double s0 = x[i] + k * s1 - s2; s2 = s1; s1 = s0; }
            double mag = 2 * sqrt(MAX(0, s1 * s1 + s2 * s2 - k * s1 * s2)) / n;
            self->_levels[b] = MAX(0, MIN(1, (20 * log10(mag + 1e-7) + 60) / 50));
        }
    }];
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *x) { [self tick]; }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];

    MPRemoteCommandCenter *rc = MPRemoteCommandCenter.sharedCommandCenter;
    [rc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { if (!self.playing) [self toggle]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { if (self.playing) [self toggle]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [self toggle]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [self next]; return MPRemoteCommandHandlerStatusSuccess; }];
    [rc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { [self prev]; return MPRemoteCommandHandlerStatusSuccess; }];
    return self;
}

- (Track *)current { return (_index >= 0 && _index < (NSInteger)_queue.count) ? _queue[_index] : nil; }
- (BOOL)playing { return _node.isPlaying; }
- (void)post:(NSString *)n { [NSNotificationCenter.defaultCenter postNotificationName:n object:nil]; }
- (void)changed { [self updateNowPlaying]; [self post:kStateChanged]; }

- (void)scanLibrary {
    NSSet *ext = [NSSet setWithArray:@[@"mp3", @"m4a", @"aac", @"wav", @"aif", @"aiff", @"caf", @"flac"]];
    NSMutableArray<Track *> *tracks = [NSMutableArray array];
    for (NSString *dir in @[@"/var/mobile/Media/Music", @"/var/mobile/Media/Downloads", @"/var/mobile/Documents"]) {
        for (NSString *rel in [NSFileManager.defaultManager enumeratorAtPath:dir]) {
            if (![ext containsObject:rel.pathExtension.lowercaseString]) continue;
            Track *t = [Track new]; t.path = [dir stringByAppendingPathComponent:rel];
            t.title = rel.lastPathComponent.stringByDeletingPathExtension; t.artist = @"";
            [tracks addObject:t];
        }
    }
    NSComparisonResult (^cmp)(Track *, Track *) = ^NSComparisonResult(Track *a, Track *b) { NSComparisonResult r = [letterFor(a.title) compare:letterFor(b.title)];
        return r != NSOrderedSame ? r : [a.title localizedStandardCompare:b.title]; };
    self.library = [tracks sortedArrayUsingComparator:cmp];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int i = 0;
        for (Track *t in tracks) {
            [t loadMeta];
            if (++i % 12 == 0) dispatch_async(dispatch_get_main_queue(), ^{ [self post:kLibraryReady]; });
        }
        dispatch_async(dispatch_get_main_queue(), ^{ self.library = [tracks sortedArrayUsingComparator:cmp]; [self post:kLibraryReady]; });
    });
}

- (void)playQueue:(NSArray<Track *> *)q index:(NSInteger)i { self.queue = q; _added = 0; [self playIndex:i]; }

- (float)level:(int)i { return self.playing ? _levels[i] : 0; }
- (void)applySound {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    _tp.rate = [d floatForKey:@"speed"]; _tp.pitch = [d floatForKey:@"pitch"] * 100;
    float hz[6] = {60, 150, 400, 1000, 2400, 15000};
    for (int i = 0; i < 6; i++) {
        AVAudioUnitEQFilterParameters *b = _eq.bands[i];
        b.filterType = AVAudioUnitEQFilterTypeParametric; b.frequency = hz[i]; b.bandwidth = 1; b.bypass = NO;
        b.gain = [d floatForKey:[NSString stringWithFormat:@"eq%d", i]];
    }
}
- (void)playIndex:(NSInteger)i { [self load:i overlap:0]; }
- (void)load:(NSInteger)i overlap:(double)overlap {
    if (i < 0 || i >= (NSInteger)_queue.count) return;
    Track *t = _queue[i];
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:t.path] error:nil];
    if (!f) return;
    _gen++; _waveGen++; _fadeLen = 0;
    if (overlap > 0) { _old = _node; _node = (_node == _a) ? _b : _a; }
    else { [_a stop]; [_b stop]; }
    [_node stop];
    _index = i; _file = f; _sr = f.processingFormat.sampleRate; _loaded = YES;
    [_engine disconnectNodeOutput:_node];
    [_engine connect:_node to:_bus fromBus:0 toBus:(_node == _a ? 0 : 1) format:f.processingFormat];
    if (!_engine.isRunning) [_engine startAndReturnError:nil];
    AVAudioFramePosition first = 0; _endFrame = f.length;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"gapless"]) {
        first = [self edge:f fromEnd:NO]; _endFrame = [self edge:f fromEnd:YES];
        if (_endFrame <= first) { first = 0; _endFrame = f.length; }
    }
    BOOL fade = overlap > 0 && [NSUserDefaults.standardUserDefaults boolForKey:@"xfOn"];
    if (fade) { _fadeLen = overlap; _fadeDone = 0; }
    _node.volume = fade ? 0 : 1;
    self.currentArt = [t fullArt]; self.wave = nil;
    self.accent = accentFromImage(self.currentArt, t.path);
    [self startAt:first];
    [self post:kTrackChanged]; [self changed];
    [self computeWave:t.path gen:_waveGen];
}
// Finds where the sound starts (or ends) so silent padding can be skipped.
- (AVAudioFramePosition)edge:(AVAudioFile *)f fromEnd:(BOOL)end {
    AVAudioFramePosition span = MIN(f.length, (AVAudioFramePosition)(f.processingFormat.sampleRate * 8));
    AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:(AVAudioFrameCount)span];
    f.framePosition = end ? f.length - span : 0;
    AVAudioFramePosition from = f.framePosition;
    if (![f readIntoBuffer:buf error:nil]) return end ? f.length : 0;
    float *p = buf.floatChannelData[0]; long n = buf.frameLength;
    for (long k = 0; k < n; k++) {
        long j = end ? n - 1 - k : k;
        if (fabsf(p[j]) > 0.003f) return from + j + (end ? 1 : 0);
    }
    return end ? f.length : 0;
}
- (void)startAt:(AVAudioFramePosition)frame {
    NSInteger g = ++_gen; [_node stop];
    _startFrame = frame; _pausedAt = frame / _sr;
    if (frame >= _endFrame) _endFrame = _file.length;
    [_node scheduleSegment:_file startingFrame:frame frameCount:(AVAudioFrameCount)(_endFrame - frame) atTime:nil completionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{ if (g == self->_gen) [self advance:0]; });
    }];
    [_node play];
}
- (NSInteger)nextIndex {
    NSInteger c = (NSInteger)_queue.count;
    if (_added == 0 && _shuffleOn && c > 1) { NSInteger n; do { n = arc4random_uniform((uint32_t)c); } while (n == _index); return n; }
    return (_index + 1) % c;
}
- (void)advance:(double)overlap {
    if (!_queue.count) return;
    NSInteger n = _repeatOn ? _index : [self nextIndex];
    if (!_repeatOn && _added > 0) _added--;
    [self load:n overlap:overlap];
}
- (void)tick {
    if (_sleepAt && _sleepAt.timeIntervalSinceNow <= 0) { _sleepAt = nil; if (self.playing) [self toggle]; return; }
    if (!self.playing) return;
    if (_fadeLen > 0) {
        _fadeDone += 0.05; double x = MIN(1, _fadeDone / _fadeLen);
        _node.volume = sin(x * M_PI_2); _old.volume = cos(x * M_PI_2);
        if (x >= 1) { [_old stop]; _fadeLen = 0; }
        return;
    }
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    double ov = [d boolForKey:@"xfOn"] ? [d floatForKey:@"xfSec"] : ([d boolForKey:@"gapless"] ? 0.1 : 0);
    if (ov > 0 && self.duration > ov * 2 && (_endFrame / _sr - self.currentTime) / _tp.rate <= ov) [self advance:ov];
}
- (void)jump:(NSInteger)i { _added = 0; [self playIndex:i]; }
- (void)enqueue:(Track *)t next:(BOOL)n {
    if (!self.current) { [self playQueue:@[t] index:0]; return; }
    NSMutableArray *q = [_queue mutableCopy];
    [q insertObject:t atIndex:MIN((NSInteger)q.count, _index + 1 + (n ? 0 : _added))];
    self.queue = q; _added++; [self post:kStateChanged];
}

- (double)duration { return _loaded ? _file.length / _sr : 0; }
- (double)currentTime {
    if (!_loaded) return 0;
    if (!_node.isPlaying) return _pausedAt;
    AVAudioTime *t = _node.lastRenderTime, *p = t ? [_node playerTimeForNodeTime:t] : nil;
    double c = p ? (_startFrame + p.sampleTime) / _sr : _startFrame / _sr;
    return MIN(MAX(c, 0), self.duration);
}

- (void)toggle {
    if (!_loaded) return;
    if (_node.isPlaying) { _pausedAt = self.currentTime; [_node pause]; [_old pause]; }
    else { if (!_engine.isRunning) [_engine startAndReturnError:nil]; [_node play]; if (_fadeLen > 0) [_old play]; }
    [self changed];
}
- (void)next { if (!_queue.count) return; NSInteger n = [self nextIndex]; if (_added > 0) _added--; [self playIndex:n]; }
- (void)prev {
    if (!_queue.count) return;
    if (self.currentTime > 3) { [self seekFraction:0]; return; }
    NSInteger c = (NSInteger)_queue.count;
    [self playIndex:(_index - 1 + c) % c];
}
- (void)seekFraction:(double)f {
    if (!_loaded) return;
    BOOL was = _node.isPlaying;
    [_old stop]; _fadeLen = 0; _node.volume = 1;
    [self startAt:(AVAudioFramePosition)(MAX(0, MIN(0.999, f)) * _file.length)];
    if (!was) [_node pause];
    [self changed];
}

- (void)saveLists { [NSUserDefaults.standardUserDefaults setObject:_lists forKey:@"playlists"]; }
- (BOOL)isFav:(Track *)t { return t && [_favs containsObject:t.path]; }
- (void)toggleFav {
    Track *t = self.current; if (!t) return;
    if ([_favs containsObject:t.path]) [_favs removeObject:t.path]; else [_favs addObject:t.path];
    [NSUserDefaults.standardUserDefaults setObject:_favs.allObjects forKey:@"favs"];
    [self post:kStateChanged];
}

// Reads the file once in the background to build the waveform bars.
- (void)computeWave:(NSString *)path gen:(NSInteger)g {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:nil];
        if (!f || f.length <= 0) return;
        int64_t total = f.length, pos = 0;
        AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:32768];
        double sums[WAVE_BARS] = {0}; long counts[WAVE_BARS] = {0};
        while (pos < total) {
            if (g != self->_waveGen) return;
            if (![f readIntoBuffer:buf frameCount:32768 error:nil] || buf.frameLength == 0) break;
            float *d = buf.floatChannelData[0];
            for (AVAudioFrameCount i = 0; i < buf.frameLength; i += 8) {
                int b = (int)(((pos + i) * WAVE_BARS) / total); if (b >= WAVE_BARS) b = WAVE_BARS - 1;
                sums[b] += fabsf(d[i]); counts[b]++;
            }
            pos += buf.frameLength;
        }
        double mx = 0.0001; double v[WAVE_BARS];
        for (int i = 0; i < WAVE_BARS; i++) { v[i] = counts[i] ? sums[i] / counts[i] : 0; mx = MAX(mx, v[i]); }
        NSMutableArray *arr = [NSMutableArray array];
        // Stretch the 5th-95th percentile range so loud songs don't look like a solid block.
        NSMutableArray<NSNumber *> *sorted = [NSMutableArray array];
        for (int i = 0; i < WAVE_BARS; i++) [sorted addObject:@(v[i])];
        [sorted sortUsingSelector:@selector(compare:)];
        double lo = sorted[WAVE_BARS / 20].doubleValue, hi = sorted[WAVE_BARS - 1 - WAVE_BARS / 20].doubleValue;
        double range = MAX(hi - lo, mx * 0.05);
        for (int i = 0; i < WAVE_BARS; i++) {
            double n = MAX(0, MIN(1, (v[i] - lo) / range));
            [arr addObject:@(0.12 + 0.88 * pow(n, 1.6))];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g == self->_waveGen) { self.wave = arr; [self post:kWaveReady]; }
        });
    });
}

- (void)updateNowPlaying {
    Track *t = self.current; if (!t || !_loaded) return;
    NSMutableDictionary *d = [@{ MPMediaItemPropertyTitle: t.title ?: @"", MPMediaItemPropertyArtist: t.artist ?: @"",
        MPMediaItemPropertyPlaybackDuration: @(self.duration), MPNowPlayingInfoPropertyElapsedPlaybackTime: @(self.currentTime),
        MPNowPlayingInfoPropertyPlaybackRate: @(self.playing ? _tp.rate : 0.0) } mutableCopy];
    UIImage *art = _currentArt;
    if (art) d[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:art.size requestHandler:^UIImage *(CGSize s) { return art; }];
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = d;
}
@end

// ---------- Icon button (vector icons) ----------
typedef NS_ENUM(NSInteger, Icon) { IconPrev, IconNext, IconPlay, IconPause, IconHeart, IconRepeat, IconShuffle, IconVolLow, IconVolHigh, IconMenu };

static void addArc(UIBezierPath *p, CGPoint c, CGFloat r, CGFloat a0, CGFloat a1) {
    [p moveToPoint:CGPointMake(c.x + r * cos(a0), c.y + r * sin(a0))];
    [p addArcWithCenter:c radius:r startAngle:a0 endAngle:a1 clockwise:YES];
}
static void addArrow(UIBezierPath *ln, UIBezierPath *fl, CGPoint from, CGPoint to, CGFloat s) {
    [ln moveToPoint:from]; [ln addLineToPoint:to];
    CGFloat dx = to.x - from.x, dy = to.y - from.y, L = hypot(dx, dy); if (L < 0.5) return; dx /= L; dy /= L;
    [fl moveToPoint:CGPointMake(to.x - dy * s * 0.8, to.y + dx * s * 0.8)];
    [fl addLineToPoint:CGPointMake(to.x + dx * s, to.y + dy * s)];
    [fl addLineToPoint:CGPointMake(to.x + dy * s * 0.8, to.y - dx * s * 0.8)];
    [fl closePath];
}

@interface IconButton : UIButton
@property (nonatomic) Icon icon; @property (nonatomic) BOOL filled; @property (nonatomic) CGFloat inset;
@property (nonatomic, strong) UIColor *color;
- (instancetype)initWithIcon:(Icon)i;
@end
@implementation IconButton
- (instancetype)initWithIcon:(Icon)i {
    self = [super initWithFrame:CGRectZero];
    if (self) { _icon = i; _color = UIColor.whiteColor; self.backgroundColor = UIColor.clearColor; }
    return self;
}
- (void)setIcon:(Icon)i { if (_icon != i) { _icon = i; [self setNeedsDisplay]; } }
- (void)setFilled:(BOOL)f { _filled = f; [self setNeedsDisplay]; }
- (void)setColor:(UIColor *)c { _color = c; [self setNeedsDisplay]; }
- (void)setHighlighted:(BOOL)h { [super setHighlighted:h]; self.alpha = h ? 0.5 : 1; }
- (void)drawRect:(CGRect)rect {
    CGRect r = CGRectInset(self.bounds, _inset, _inset);
    CGFloat x = r.origin.x, y = r.origin.y, w = r.size.width, h = r.size.height;
    [_color setFill]; [_color setStroke];
    UIBezierPath *ln = [UIBezierPath bezierPath], *fl = [UIBezierPath bezierPath];
    ln.lineWidth = fl.lineWidth = 1.8; ln.lineCapStyle = fl.lineCapStyle = kCGLineCapRound; ln.lineJoinStyle = fl.lineJoinStyle = kCGLineJoinRound;
    switch (_icon) {
        case IconPrev: case IconNext: {
            BOOL nx = (_icon == IconNext);
            for (int k = 0; k < 2; k++) {
                CGFloat bx = x + k * w / 2;
                if (nx) { [fl moveToPoint:CGPointMake(bx, y)]; [fl addLineToPoint:CGPointMake(bx + w / 2, y + h / 2)]; [fl addLineToPoint:CGPointMake(bx, y + h)]; }
                else { [fl moveToPoint:CGPointMake(bx + w / 2, y)]; [fl addLineToPoint:CGPointMake(bx, y + h / 2)]; [fl addLineToPoint:CGPointMake(bx + w / 2, y + h)]; }
                [fl closePath];
            }
            break; }
        case IconPlay:
            [fl moveToPoint:CGPointMake(x + w * 0.15, y)]; [fl addLineToPoint:CGPointMake(x + w, y + h / 2)];
            [fl addLineToPoint:CGPointMake(x + w * 0.15, y + h)]; [fl closePath]; break;
        case IconPause:
            [fl appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x + w * 0.1, y, w * 0.28, h) cornerRadius:1.5]];
            [fl appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x + w * 0.62, y, w * 0.28, h) cornerRadius:1.5]]; break;
        case IconHeart: {
            UIBezierPath *p = _filled ? fl : ln;
            [p moveToPoint:CGPointMake(x + w / 2, y + h)];
            [p addCurveToPoint:CGPointMake(x, y + h * 0.35) controlPoint1:CGPointMake(x + w * 0.1, y + h * 0.75) controlPoint2:CGPointMake(x, y + h * 0.55)];
            [p addCurveToPoint:CGPointMake(x + w / 2, y + h * 0.25) controlPoint1:CGPointMake(x, y + h * 0.1) controlPoint2:CGPointMake(x + w * 0.4, y + h * 0.05)];
            [p addCurveToPoint:CGPointMake(x + w, y + h * 0.35) controlPoint1:CGPointMake(x + w * 0.6, y + h * 0.05) controlPoint2:CGPointMake(x + w, y + h * 0.1)];
            [p addCurveToPoint:CGPointMake(x + w / 2, y + h) controlPoint1:CGPointMake(x + w, y + h * 0.55) controlPoint2:CGPointMake(x + w * 0.9, y + h * 0.75)];
            [p closePath]; break; }
        case IconRepeat: {
            CGPoint c = CGPointMake(x + w / 2, y + h / 2); CGFloat rad = w * 0.4;
            addArc(ln, c, rad, 0.3 * M_PI, 1.8 * M_PI);
            CGPoint a = CGPointMake(c.x + rad * cos(1.72 * M_PI), c.y + rad * sin(1.72 * M_PI));
            CGPoint b = CGPointMake(c.x + rad * cos(1.8 * M_PI), c.y + rad * sin(1.8 * M_PI));
            addArrow(ln, fl, a, b, 4.5); break; }
        case IconShuffle:
            addArrow(ln, fl, CGPointMake(x, y + h * 0.75), CGPointMake(x + w * 0.82, y + h * 0.25), 4.5);
            addArrow(ln, fl, CGPointMake(x, y + h * 0.25), CGPointMake(x + w * 0.82, y + h * 0.75), 4.5); break;
        case IconVolLow: case IconVolHigh: {
            [fl appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(x, y + h * 0.36, w * 0.18, h * 0.28)]];
            [fl moveToPoint:CGPointMake(x + w * 0.18, y + h * 0.36)]; [fl addLineToPoint:CGPointMake(x + w * 0.45, y + h * 0.12)];
            [fl addLineToPoint:CGPointMake(x + w * 0.45, y + h * 0.88)]; [fl addLineToPoint:CGPointMake(x + w * 0.18, y + h * 0.64)]; [fl closePath];
            if (_icon == IconVolHigh) {
                CGPoint c = CGPointMake(x + w * 0.45, y + h / 2);
                addArc(ln, c, w * 0.22, -0.27 * M_PI, 0.27 * M_PI); addArc(ln, c, w * 0.40, -0.27 * M_PI, 0.27 * M_PI);
            }
            break; }
        case IconMenu:
            ln.lineWidth = 2.2;
            for (int k = 0; k < 3; k++) { [ln moveToPoint:CGPointMake(x, y + h * (0.15 + 0.35 * k))]; [ln addLineToPoint:CGPointMake(x + w, y + h * (0.15 + 0.35 * k))]; }
            break;
    }
    [ln stroke]; [fl fill]; [fl stroke];
}
@end

// ---------- Waveform seek bar ----------
@interface WaveView : UIView
@property (nonatomic, strong) NSArray<NSNumber *> *wave;
@property (nonatomic) CGFloat progress;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, copy) void (^onScrub)(CGFloat p, BOOL ended);
@end
@implementation WaveView
- (instancetype)initWithFrame:(CGRect)f { self = [super initWithFrame:f]; if (self) { self.backgroundColor = UIColor.clearColor; _accent = UIColor.redColor; } return self; }
- (void)setProgress:(CGFloat)p { if (fabs(p - _progress) > 0.0005) { _progress = p; [self setNeedsDisplay]; } }
- (void)setWave:(NSArray<NSNumber *> *)w { _wave = w; [self setNeedsDisplay]; }
- (void)setAccent:(UIColor *)a { _accent = a; [self setNeedsDisplay]; }
- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height, slot = W / WAVE_BARS;
    for (int i = 0; i < WAVE_BARS; i++) {
        CGFloat v = (_wave.count == WAVE_BARS) ? _wave[i].floatValue : 0.18 + 0.1 * sin(i * 0.7);
        CGFloat bh = MAX(3, v * H);
        BOOL played = ((i + 0.5) / WAVE_BARS) <= _progress;
        CGContextSetFillColorWithColor(c, (played ? _accent : [UIColor colorWithWhite:0.75 alpha:0.75]).CGColor);
        CGContextFillRect(c, CGRectMake(i * slot + slot * 0.2, (H - bh) / 2, slot * 0.55, bh));
    }
}
- (void)scrub:(NSSet<UITouch *> *)t ended:(BOOL)e {
    CGFloat p = MAX(0, MIN(1, [t.anyObject locationInView:self].x / self.bounds.size.width));
    self.progress = p; if (_onScrub) _onScrub(p, e);
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self scrub:t ended:NO]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self scrub:t ended:NO]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self scrub:t ended:YES]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self scrub:t ended:YES]; }
@end

// ---------- Volume slider, vertically centered ----------
@interface CenteredVolumeView : MPVolumeView
@end
@implementation CenteredVolumeView
- (CGRect)volumeSliderRectForBounds:(CGRect)bounds {
    CGRect r = [super volumeSliderRectForBounds:bounds];
    r.origin.y = CGRectGetMidY(bounds) - r.size.height / 2;
    return r;
}
@end

// ---------- Queue ----------
@interface QueueVC : UITableViewController
@end
@implementation QueueVC
- (void)viewDidLoad {
    [super viewDidLoad]; self.title = @"Queue";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    self.navigationItem.rightBarButtonItems = @[self.editButtonItem, [[UIBarButtonItem alloc] initWithTitle:@"Options" style:UIBarButtonItemStylePlain target:self action:@selector(options)]];
    [NSNotificationCenter.defaultCenter addObserver:self.tableView selector:@selector(reloadData) name:kTrackChanged object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self.tableView]; }
- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)start { return MAX(0, PL.index); }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return PL.current ? PL.queue.count - [self start] : 0; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    Track *t = PL.queue[[self start] + ip.row];
    c.textLabel.text = t.title; c.detailTextLabel.text = ip.row ? t.artist : @"Now playing";
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip { [PL jump:[self start] + ip.row]; }
- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip { return ip.row > 0; }
- (NSIndexPath *)tableView:(UITableView *)tv targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)a toProposedIndexPath:(NSIndexPath *)b { return b.row ? b : a; }
- (void)tableView:(UITableView *)tv moveRowAtIndexPath:(NSIndexPath *)a toIndexPath:(NSIndexPath *)b {
    NSMutableArray *q = [PL.queue mutableCopy]; Track *t = q[[self start] + a.row];
    [q removeObjectAtIndex:[self start] + a.row]; [q insertObject:t atIndex:[self start] + b.row]; PL.queue = q; PL.added = 0;
}
- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)st forRowAtIndexPath:(NSIndexPath *)ip {
    NSMutableArray *q = [PL.queue mutableCopy]; [q removeObjectAtIndex:[self start] + ip.row]; PL.queue = q; PL.added = 0; [tv reloadData];
}
- (void)options {
    if (!PL.current) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:@"Shuffle upcoming" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSMutableArray *q = [PL.queue mutableCopy];
        for (NSInteger i = q.count - 1; i > PL.index + 1; i--) [q exchangeObjectAtIndex:i withObjectAtIndex:PL.index + 1 + arc4random_uniform((uint32_t)(i - PL.index))];
        PL.queue = q; PL.added = 0; [self.tableView reloadData];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Save as playlist" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSDateFormatter *df = [NSDateFormatter new]; df.dateFormat = @"MMM d, HH:mm:ss";
        PL.lists[[@"Queue " stringByAppendingString:[df stringFromDate:NSDate.date]]] = [PL.queue valueForKey:@"path"]; [PL saveLists];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Clear upcoming" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        PL.queue = [PL.queue subarrayWithRange:NSMakeRange(0, PL.index + 1)]; PL.added = 0; [self.tableView reloadData];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

// ---------- Settings ----------
@interface SettingsVC : UIViewController { UIScrollView *_scroll; CGFloat _y; }
@end
@implementation SettingsVC
- (void)viewDidLoad {
    [super viewDidLoad]; self.title = @"Settings"; self.view.backgroundColor = UIColor.whiteColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Reset sound" style:UIBarButtonItemStylePlain target:self action:@selector(reset)];
    _scroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; [self.view addSubview:_scroll];
    [self build];
}
- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }
- (UILabel *)text:(NSString *)t {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, _y, UIScreen.mainScreen.bounds.size.width - 40, 30)];
    l.text = t; [_scroll addSubview:l]; _y += 32; return l;
}
- (void)toggleRow:(NSString *)title key:(NSString *)key {
    UILabel *l = [self text:title];
    UISwitch *w = [UISwitch new]; w.frame = CGRectMake(CGRectGetMaxX(l.frame) - 51, l.frame.origin.y, 51, 31);
    w.on = [NSUserDefaults.standardUserDefaults boolForKey:key]; w.accessibilityIdentifier = key;
    [w addTarget:self action:@selector(flip:) forControlEvents:UIControlEventValueChanged]; [_scroll addSubview:w]; _y += 6;
}
- (void)slider:(NSString *)title key:(NSString *)key min:(float)lo max:(float)hi {
    UILabel *l = [self text:@""];
    UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(20, _y, l.frame.size.width, 30)];
    s.minimumValue = lo; s.maximumValue = hi; s.value = [NSUserDefaults.standardUserDefaults floatForKey:key]; s.accessibilityIdentifier = key; s.accessibilityLabel = title;
    l.text = [NSString stringWithFormat:@"%@: %.2f", title, s.value]; s.tag = l.hash;
    [s addTarget:self action:@selector(slid:) forControlEvents:UIControlEventValueChanged]; [_scroll addSubview:s]; _y += 38;
}
- (void)build {
    _y = 16;
    [self toggleRow:@"Crossfade" key:@"xfOn"];
    [self slider:@"Crossfade seconds" key:@"xfSec" min:1 max:12];
    [self toggleRow:@"Gapless playback" key:@"gapless"];
    [self text:@"Sleep timer (minutes)"];
    UISegmentedControl *g = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"15", @"30", @"45", @"60"]];
    g.frame = CGRectMake(20, _y, UIScreen.mainScreen.bounds.size.width - 40, 30);
    [g addTarget:self action:@selector(sleep:) forControlEvents:UIControlEventValueChanged]; [_scroll addSubview:g]; _y += 46;
    if (PL.sleepAt) [self text:[NSString stringWithFormat:@"%.0f min remaining", ceil(PL.sleepAt.timeIntervalSinceNow / 60)]];
    else g.selectedSegmentIndex = 0;
    [self slider:@"Speed" key:@"speed" min:0.5 max:2];
    [self slider:@"Pitch (semitones)" key:@"pitch" min:-12 max:12];
    [self text:@"Equalizer (dB)"];
    NSArray *names = @[@"60 Hz", @"150 Hz", @"400 Hz", @"1 kHz", @"2.4 kHz", @"15 kHz"];
    for (int i = 0; i < 6; i++) [self slider:names[i] key:[NSString stringWithFormat:@"eq%d", i] min:-12 max:12];
    _scroll.contentSize = CGSizeMake(0, _y + 30);
}
- (void)flip:(UISwitch *)w { [NSUserDefaults.standardUserDefaults setBool:w.on forKey:w.accessibilityIdentifier]; }
- (void)slid:(UISlider *)s {
    [NSUserDefaults.standardUserDefaults setFloat:s.value forKey:s.accessibilityIdentifier]; [PL applySound];
    for (UIView *v in _scroll.subviews)
        if ([v isKindOfClass:UILabel.class] && (NSInteger)v.hash == s.tag) ((UILabel *)v).text = [NSString stringWithFormat:@"%@: %.2f", s.accessibilityLabel, s.value];
}
- (void)sleep:(UISegmentedControl *)g {
    NSInteger m = g.selectedSegmentIndex * 15;
    PL.sleepAt = m ? [NSDate dateWithTimeIntervalSinceNow:m * 60] : nil;
}
- (void)reset {
    for (NSString *k in @[@"speed", @"pitch", @"eq0", @"eq1", @"eq2", @"eq3", @"eq4", @"eq5"]) [NSUserDefaults.standardUserDefaults removeObjectForKey:k];
    [PL applySound];
    for (UIView *v in [_scroll.subviews copy]) [v removeFromSuperview];
    [self build];
}
@end

@interface UIViewController (JBMenus)
- (void)openQueue; - (void)openSettings; - (UIButton *)topButton:(NSString *)t action:(SEL)a;
@end
@implementation UIViewController (JBMenus)
- (void)openQueue { [self presentViewController:[[UINavigationController alloc] initWithRootViewController:[QueueVC new]] animated:YES completion:nil]; }
- (void)openSettings { [self presentViewController:[[UINavigationController alloc] initWithRootViewController:[SettingsVC new]] animated:YES completion:nil]; }
- (UIButton *)topButton:(NSString *)t action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem]; [b setTitle:t forState:UIControlStateNormal]; b.tintColor = UIColor.whiteColor;
    b.titleLabel.font = [UIFont systemFontOfSize:t.length > 2 ? 16 : 26];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:b]; return b;
}
@end

// ---------- Visualizer ----------
@interface VisualizerView : UIView { CGFloat _shown[24]; }
- (void)step;
@end
@implementation VisualizerView
- (void)step {
    for (int i = 0; i < 24; i++) _shown[i] = MAX([PL level:i], _shown[i] * 0.85);  // fast rise, slow fall
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height, slot = (W - 20) / 24;
    for (int i = 0; i < 24; i++) {
        CGFloat h = MAX(4, _shown[i] * (H - 40));
        [[PL.accent colorWithAlphaComponent:0.55 + 0.45 * _shown[i]] setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(10 + i * slot + 1, H - 20 - h, slot - 2, h) cornerRadius:2] fill];
    }
}
@end

// ---------- Now Playing screen ----------
@interface NowPlayingVC : UIViewController {
    CAGradientLayer *_grad; UIImageView *_bgArt, *_art; UIVisualEffectView *_blur;
    UILabel *_note, *_title, *_artist, *_t1, *_t2; WaveView *_wave;
    IconButton *_menu, *_prev, *_play, *_next, *_heart, *_rep, *_shuf, *_vl, *_vh;
    UIButton *_qb, *_sb; UIView *_card; VisualizerView *_viz; MPVolumeView *_vol; CADisplayLink *_link; BOOL _dragging;
}
@end
@implementation NowPlayingVC

- (UILabel *)label:(CGFloat)size color:(UIColor *)c {
    UILabel *l = [UILabel new]; l.font = [UIFont systemFontOfSize:size]; l.textColor = c; l.textAlignment = NSTextAlignmentCenter; [self.view addSubview:l]; return l;
}
- (IconButton *)icon:(Icon)i action:(SEL)a {
    IconButton *b = [[IconButton alloc] initWithIcon:i]; [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:b]; return b;
}
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _grad = [CAGradientLayer layer]; [self.view.layer insertSublayer:_grad atIndex:0];
    _bgArt = [UIImageView new]; _bgArt.contentMode = UIViewContentModeScaleAspectFill; _bgArt.clipsToBounds = YES; _bgArt.alpha = 0.22; [self.view addSubview:_bgArt];
    _blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]]; [self.view addSubview:_blur];
    _art = [UIImageView new]; _art.contentMode = UIViewContentModeScaleAspectFill; _art.clipsToBounds = YES;
    _art.backgroundColor = [UIColor colorWithWhite:0.25 alpha:1]; _art.layer.cornerRadius = 4;
    _card = [UIView new]; [self.view addSubview:_card]; [_card addSubview:_art];
    _viz = [VisualizerView new]; _viz.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1]; _viz.layer.cornerRadius = 4; _viz.clipsToBounds = YES; _viz.hidden = YES; [_card addSubview:_viz];
    [_card addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(flipArt)]];
    _note = [UILabel new]; _note.text = @"♪"; _note.font = [UIFont systemFontOfSize:90]; _note.textColor = [UIColor colorWithWhite:0.5 alpha:1]; _note.textAlignment = NSTextAlignmentCenter; [_art addSubview:_note];
    _title = [self label:22 color:UIColor.whiteColor]; _artist = [self label:12 color:[UIColor colorWithWhite:0.75 alpha:1]];
    _t1 = [self label:12 color:[UIColor colorWithWhite:0.8 alpha:1]]; _t1.textAlignment = NSTextAlignmentRight;
    _t2 = [self label:12 color:[UIColor colorWithWhite:0.8 alpha:1]]; _t2.textAlignment = NSTextAlignmentLeft;
    _wave = [WaveView new]; [self.view addSubview:_wave];
    __weak NowPlayingVC *ws = self;
    _wave.onScrub = ^(CGFloat p, BOOL ended) {
        NowPlayingVC *s = ws; if (!s) return;
        s->_dragging = !ended;
        if (ended) [PL seekFraction:p]; else s->_t1.text = fmtTime(p * PL.duration);
    };
    _menu = [self icon:IconMenu action:@selector(back)];
    _qb = [self topButton:@"Queue" action:@selector(openQueue)]; _sb = [self topButton:@"⚙︎" action:@selector(openSettings)];
    _prev = [self icon:IconPrev action:@selector(doPrev)];
    _next = [self icon:IconNext action:@selector(doNext)];
    _play = [self icon:IconPlay action:@selector(doToggle)]; _play.inset = 24; _play.clipsToBounds = YES;
    _heart = [self icon:IconHeart action:@selector(doHeart)];
    _rep = [self icon:IconRepeat action:@selector(doRepeat)];
    _shuf = [self icon:IconShuffle action:@selector(doShuffle)];
    _vl = [self icon:IconVolLow action:@selector(noop)]; _vh = [self icon:IconVolHigh action:@selector(noop)];
    _vl.userInteractionEnabled = _vh.userInteractionEnabled = NO;
    _vol = [[CenteredVolumeView alloc] initWithFrame:CGRectZero]; _vol.showsRouteButton = NO; [self.view addSubview:_vol];

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(reload) name:kTrackChanged object:nil];
    [nc addObserver:self selector:@selector(refreshState) name:kStateChanged object:nil];
    [nc addObserver:self selector:@selector(waveReady) name:kWaveReady object:nil];
}
- (void)dealloc { [_link invalidate]; [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)viewWillAppear:(BOOL)a {
    [super viewWillAppear:a]; [self reload];
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    _link.preferredFramesPerSecond = 20; [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)viewWillDisappear:(BOOL)a { [super viewWillDisappear:a]; [_link invalidate]; _link = nil; PL.visualizing = NO; }

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat W = self.view.bounds.size.width, H = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bot = self.view.safeAreaInsets.bottom;
    _grad.frame = _bgArt.frame = _blur.frame = self.view.bounds;
    _menu.frame = CGRectMake(20, top + 14, 28, 24);
    _sb.frame = CGRectMake(W - 52, top + 8, 36, 36); _qb.frame = CGRectMake(W - 116, top + 8, 60, 36);
    CGFloat side = MIN(W * 0.62, H * 0.34), y = top + 62;
    _card.frame = CGRectMake((W - side) / 2, y, side, side); _art.frame = _viz.frame = _card.bounds; _note.frame = _art.bounds; y += side + 18;
    _title.frame = CGRectMake(24, y, W - 48, 30); y += 32;
    _artist.frame = CGRectMake(24, y, W - 48, 18); y += 34;
    _wave.frame = CGRectMake(24, y, W - 48, 56); y += 60;
    _t1.frame = CGRectMake(W / 2 - 86, y, 72, 16); _t2.frame = CGRectMake(W / 2 + 14, y, 72, 16); y += 22;
    CGFloat rowY = H - bot - 56, pb = 68;
    y += MAX(0, (rowY - y - pb) * 0.4);
    _play.frame = CGRectMake((W - pb) / 2, y, pb, pb); _play.layer.cornerRadius = pb / 2;
    _prev.frame = CGRectMake(W / 2 - 100 - 20, y + pb / 2 - 16, 40, 32);
    _next.frame = CGRectMake(W / 2 + 100 - 20, y + pb / 2 - 16, 40, 32);
    _heart.frame = CGRectMake(24, rowY, 26, 24); _rep.frame = CGRectMake(62, rowY, 24, 24);
    _vl.frame = CGRectMake(100, rowY, 16, 24);
    CGFloat sx = W - 24 - 26, vx = sx - 36;
    _shuf.frame = CGRectMake(sx, rowY, 26, 24); _vh.frame = CGRectMake(vx, rowY, 24, 24);
    _vol.frame = CGRectMake(115, rowY - 3, vx - 8 - 115, 30);
    [self styleVolume];
}

- (void)flipArt {
    BOOL toViz = _viz.hidden;
    [UIView transitionWithView:_card duration:0.45 options:UIViewAnimationOptionTransitionFlipFromRight animations:^{
        self->_viz.hidden = !toViz; self->_art.hidden = toViz;
    } completion:nil];
}

- (void)styleVolume {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(12, 12), NO, 0);
    [PL.accent setFill]; [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 12, 12)] fill];
    UIImage *dot = UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    for (UIView *v in _vol.subviews) {
        if (![v isKindOfClass:UISlider.class]) continue;
        UISlider *s = (UISlider *)v;
        s.minimumTrackTintColor = PL.accent; s.maximumTrackTintColor = [UIColor colorWithWhite:0.5 alpha:1];
        [s setThumbImage:dot forState:UIControlStateNormal]; [s setThumbImage:dot forState:UIControlStateHighlighted];
    }
}

- (void)reload {
    Player *p = PL; Track *t = p.current; UIImage *img = p.currentArt;
    _title.text = t.title ?: @"Nothing playing"; _artist.text = t.artist ?: @"";
    _art.image = img; _note.hidden = (img != nil); _bgArt.image = img; _wave.wave = p.wave;
    [self applyTheme]; [self refreshState];
}
- (void)waveReady { _wave.wave = PL.wave; }

- (void)applyTheme {
    UIColor *a = PL.accent; CGFloat h = 0, s = 0, b = 0, al = 0; [a getHue:&h saturation:&s brightness:&b alpha:&al];
    _grad.colors = gradientColors(a);
    _play.backgroundColor = a; _play.color = (s < 0.45) ? [UIColor colorWithWhite:0.2 alpha:1] : UIColor.whiteColor;
    _wave.accent = a; [self styleVolume];
}

- (void)refreshState {
    Player *p = PL; UIColor *dim = [UIColor colorWithWhite:0.7 alpha:1];
    _play.icon = p.playing ? IconPause : IconPlay;
    BOOL fav = [p isFav:p.current]; _heart.filled = fav; _heart.color = fav ? p.accent : dim;
    _rep.color = p.repeatOn ? p.accent : dim; _shuf.color = p.shuffleOn ? p.accent : dim;
    _vl.color = _vh.color = dim;
}

- (void)tick {
    PL.visualizing = !_viz.hidden; if (!_viz.hidden) [_viz step];
    Player *p = PL; double d = p.duration;
    if (!_dragging) { double c = p.currentTime; _wave.progress = d > 0 ? c / d : 0; _t1.text = fmtTime(c); }
    _t2.text = fmtTime(d);
}

- (void)back { [self.navigationController popViewControllerAnimated:YES]; }
- (void)doPrev { [PL prev]; }
- (void)doNext { [PL next]; }
- (void)doToggle { [PL toggle]; }
- (void)doHeart { [PL toggleFav]; }
- (void)doRepeat { PL.repeatOn = !PL.repeatOn; [self refreshState]; }
- (void)doShuffle { PL.shuffleOn = !PL.shuffleOn; [self refreshState]; }
- (void)noop {}
@end

// ---------- Library screen ----------
@interface LibraryVC : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate> {
    UIButton *_qb, *_sb; UISearchBar *_search; UIButton *_back; NSString *_openList; NSArray<NSString *> *_names;
    CAGradientLayer *_grad; UILabel *_head, *_sub, *_empty; UISegmentedControl *_seg; UITableView *_table;
    IconButton *_shufAll, *_miniPlay; UIView *_mini; UIImageView *_miniArt; UILabel *_miniTitle, *_miniArtist;
    NSArray<Track *> *_shown;
}
@end
@implementation LibraryVC

- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _grad = [CAGradientLayer layer]; _grad.colors = gradientColors(PL.accent); [self.view.layer insertSublayer:_grad atIndex:0];
    _head = [UILabel new]; _head.text = @"Library"; _head.font = [UIFont boldSystemFontOfSize:34]; _head.textColor = UIColor.whiteColor; [self.view addSubview:_head];
    _sub = [UILabel new]; _sub.font = [UIFont systemFontOfSize:13]; _sub.textColor = [UIColor colorWithWhite:0.7 alpha:1]; [self.view addSubview:_sub];
    _shufAll = [[IconButton alloc] initWithIcon:IconShuffle]; [_shufAll addTarget:self action:@selector(shuffleAll) forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:_shufAll];
    _qb = [self topButton:@"Queue" action:@selector(openQueue)]; _sb = [self topButton:@"⚙︎" action:@selector(openSettings)];
    _seg = [[UISegmentedControl alloc] initWithItems:@[@"All songs", @"Favorites", @"Playlists"]]; _seg.selectedSegmentIndex = 0;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged]; [self.view addSubview:_seg];
    _table = [UITableView new]; _table.backgroundColor = UIColor.clearColor; _table.dataSource = self; _table.delegate = self;
    _table.rowHeight = 66; _table.separatorColor = [UIColor colorWithWhite:1 alpha:0.12]; _table.separatorInset = UIEdgeInsetsMake(0, 90, 0, 0);
    _table.tableFooterView = [UIView new];
    _table.sectionIndexBackgroundColor = UIColor.clearColor; _table.sectionIndexColor = UIColor.whiteColor; [self.view addSubview:_table];
    _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [_table addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)]];
    _search = [UISearchBar new]; _search.searchBarStyle = UISearchBarStyleMinimal; _search.barStyle = UIBarStyleBlack;
    _search.keyboardAppearance = UIKeyboardAppearanceDark; _search.placeholder = @"Search"; _search.delegate = self; [self.view addSubview:_search];
    _back = [UIButton buttonWithType:UIButtonTypeSystem]; [_back setTitle:@"‹ All playlists" forState:UIControlStateNormal];
    _back.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [_back addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:_back];
    _empty = [UILabel new]; _empty.numberOfLines = 0; _empty.textAlignment = NSTextAlignmentCenter; _empty.textColor = [UIColor colorWithWhite:0.6 alpha:1]; [self.view addSubview:_empty];

    _mini = [UIView new]; _mini.backgroundColor = [UIColor colorWithWhite:0.2 alpha:0.96]; _mini.layer.cornerRadius = 10; _mini.clipsToBounds = YES; _mini.hidden = YES;
    [_mini addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openPlayer)]];
    _miniArt = [UIImageView new]; _miniArt.layer.cornerRadius = 4; _miniArt.clipsToBounds = YES; [_mini addSubview:_miniArt];
    _miniTitle = [UILabel new]; _miniTitle.font = [UIFont systemFontOfSize:15]; _miniTitle.textColor = UIColor.whiteColor; [_mini addSubview:_miniTitle];
    _miniArtist = [UILabel new]; _miniArtist.font = [UIFont systemFontOfSize:12]; _miniArtist.textColor = [UIColor colorWithWhite:0.7 alpha:1]; [_mini addSubview:_miniArtist];
    _miniPlay = [[IconButton alloc] initWithIcon:IconPlay]; _miniPlay.inset = 8; [_miniPlay addTarget:self action:@selector(miniToggle) forControlEvents:UIControlEventTouchUpInside]; [_mini addSubview:_miniPlay];
    [self.view addSubview:_mini];

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *n in @[kLibraryReady, kTrackChanged, kStateChanged]) [nc addObserver:self selector:@selector(refresh) name:n object:nil];
    [self refresh];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat W = self.view.bounds.size.width, H = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top, bot = self.view.safeAreaInsets.bottom;
    _grad.frame = self.view.bounds;
    _sb.frame = CGRectMake(W - 100, top + 18, 36, 36); _qb.frame = CGRectMake(W - 166, top + 18, 60, 36);
    _head.frame = CGRectMake(24, top + 12, W - 196, 40); _head.adjustsFontSizeToFitWidth = YES; _sub.frame = CGRectMake(24, top + 52, W - 100, 18);
    _shufAll.frame = CGRectMake(W - 24 - 30, top + 24, 30, 24);
    _seg.frame = CGRectMake(24, top + 82, W - 48, 30);
    _search.frame = CGRectMake(16, top + 116, W - 32, 44); _back.frame = CGRectMake(24, top + 50, 160, 24);
    _table.frame = CGRectMake(0, top + 164, W, H - top - 164);
    _table.contentInset = UIEdgeInsetsMake(0, 0, _mini.hidden ? bot : 72 + bot, 0);
    _empty.frame = CGRectMake(24, top + 200, W - 48, 100);
    _mini.frame = CGRectMake(12, H - bot - 64, W - 24, 56);
    _miniArt.frame = CGRectMake(8, 8, 40, 40); _miniTitle.frame = CGRectMake(58, 9, W - 24 - 58 - 56, 20);
    _miniArtist.frame = CGRectMake(58, 30, W - 24 - 58 - 56, 16); _miniPlay.frame = CGRectMake(W - 24 - 50, 4, 48, 48);
}

- (void)segChanged { _openList = nil; _search.text = @""; [_search resignFirstResponder]; [self refresh]; }
- (void)searchBar:(UISearchBar *)b textDidChange:(NSString *)t { [self refresh]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)b { [b resignFirstResponder]; }
- (BOOL)showingNames { return _seg.selectedSegmentIndex == 2 && !_openList; }

- (void)refresh {
    Player *p = PL; NSArray<Track *> *all = p.library ?: @[];
    NSString *q = _search.text ?: @"";
    NSMutableArray<Track *> *source = [NSMutableArray array];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if ([self showingNames]) {
        for (NSString *n in [p.lists.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
            if (!q.length || [n localizedStandardContainsString:q]) [names addObject:n];
    } else if (_seg.selectedSegmentIndex == 2) {
        for (NSString *path in p.lists[_openList])
            for (Track *t in all) if ([t.path isEqualToString:path]) { [source addObject:t]; break; }
    } else {
        for (Track *t in all) if (_seg.selectedSegmentIndex == 0 || [p isFav:t]) [source addObject:t];
    }
    if (q.length) {
        NSMutableArray<Track *> *hits = [NSMutableArray array];
        for (Track *t in source) if ([t.title localizedStandardContainsString:q] || [t.artist localizedStandardContainsString:q]) [hits addObject:t];
        source = hits;
    }
    _shown = source; _names = names;
    _head.text = _openList ?: @"Library";
    _back.hidden = (_openList == nil); _sub.hidden = !_back.hidden; _back.tintColor = p.accent;
    _sub.text = [NSString stringWithFormat:@"%lu songs", (unsigned long)all.count];
    _empty.hidden = [self showingNames] || _shown.count > 0;
    if (q.length) _empty.text = @"No matches.";
    else if (_openList) _empty.text = @"This playlist is empty.\nPress and hold a song to add it.";
    else if (_seg.selectedSegmentIndex == 1) _empty.text = @"No favorites yet.\nTap the heart on the player screen.";
    else _empty.text = @"No songs found.\nCopy audio files to\n/var/mobile/Media/Music";
    Track *c = p.current; _mini.hidden = (c == nil);
    if (c) {
        _miniTitle.text = c.title; _miniArtist.text = c.artist; _miniArt.image = c.thumb ?: placeholderThumb();
        _miniPlay.icon = p.playing ? IconPause : IconPlay;
    }
    _seg.tintColor = p.accent; _shufAll.color = p.accent; _grad.colors = gradientColors(p.accent);
    [_table reloadData]; [self.view setNeedsLayout];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [self showingNames] ? _names.count + 1 : _shown.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"c"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
        c.backgroundColor = UIColor.clearColor; c.textLabel.font = [UIFont systemFontOfSize:16];
        c.detailTextLabel.font = [UIFont systemFontOfSize:12]; c.detailTextLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1];
        c.imageView.layer.cornerRadius = 4; c.imageView.clipsToBounds = YES;
        c.selectedBackgroundView = ({ UIView *v = [UIView new]; v.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; v; });
    }
    if ([self showingNames]) {
        BOOL isNew = (ip.row == 0);
        c.imageView.image = nil;
        c.textLabel.text = isNew ? @"+ New or import playlist" : _names[ip.row - 1];
        c.textLabel.textColor = isNew ? PL.accent : UIColor.whiteColor;
        c.detailTextLabel.text = isNew ? nil : [NSString stringWithFormat:@"%lu songs", (unsigned long)PL.lists[_names[ip.row - 1]].count];
        return c;
    }
    Track *t = _shown[ip.row];
    c.textLabel.text = t.title; c.imageView.image = t.thumb ?: placeholderThumb();
    c.detailTextLabel.text = t.duration > 0 ? [NSString stringWithFormat:@"%@  ·  %@", t.artist, fmtTime(t.duration)] : t.artist;
    c.textLabel.textColor = (t == PL.current) ? PL.accent : UIColor.whiteColor;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    [_search resignFirstResponder];
    if ([self showingNames]) {
        if (ip.row == 0) [self newPlaylistWith:nil];
        else { _openList = _names[ip.row - 1]; _search.text = @""; [self refresh]; }
        return;
    }
    Track *t = _shown[ip.row];
    if (t != PL.current) [PL playQueue:_shown index:ip.row];
    [self openPlayer];
}
- (void)add:(NSString *)path to:(NSString *)name {
    NSArray<NSString *> *items = PL.lists[name] ?: @[];
    if (path && ![items containsObject:path]) items = [items arrayByAddingObject:path];
    PL.lists[name] = items; [PL saveLists]; [self refresh];
}
- (void)newPlaylistWith:(NSString *)path {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"New playlist" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) { f.placeholder = @"Name"; }];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Create" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *n = [wa.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (n.length) [self add:path to:n];
    }]];
    if (!path) [a addAction:[UIAlertAction actionWithTitle:@"Import from files" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self importFiles]; });
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
- (Track *)findTitle:(NSString *)title artist:(NSString *)artist {
    NSString *t = matchKey(title), *a = matchKey([[artist componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@";,"]] firstObject]);
    if (!t.length) return nil;
    for (Track *k in PL.library)
        if ([matchKey(k.title) isEqualToString:t] && (!a.length || [matchKey(k.artist) containsString:a])) return k;
    for (Track *k in PL.library) {
        NSString *file = matchKey(k.path.lastPathComponent.stringByDeletingPathExtension);
        if ([file containsString:t] && a.length && [file containsString:a]) return k;
    }
    return nil;
}
- (void)importFiles {
    NSMutableString *report = [NSMutableString string];
    for (NSString *dir in @[@"/var/mobile/Media/Music", @"/var/mobile/Media/Downloads", @"/var/mobile/Documents"]) {
        for (NSString *rel in [NSFileManager.defaultManager enumeratorAtPath:dir]) {
            NSString *ext = rel.pathExtension.lowercaseString;
            BOOL csv = [ext isEqualToString:@"csv"];
            if (!csv && ![ext hasPrefix:@"m3u"]) continue;
            NSString *file = [dir stringByAppendingPathComponent:rel];
            NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil]
                ?: [NSString stringWithContentsOfFile:file encoding:NSISOLatin1StringEncoding error:nil];
            if (!text) continue;
            NSMutableArray<NSString *> *paths = [NSMutableArray array]; NSUInteger total = 0;
            if (csv) {
                NSArray<NSArray<NSString *> *> *rows = parseCSV(text);
                NSInteger ti = -1, ai = -1;
                for (NSUInteger i = 0; i < rows.firstObject.count; i++) {
                    NSString *h = rows.firstObject[i];
                    if ([h isEqualToString:@"Track Name"]) ti = i;
                    if ([h hasPrefix:@"Artist Name"]) ai = i;
                }
                if (ti < 0) continue;
                for (NSUInteger r = 1; r < rows.count; r++) {
                    if ((NSInteger)rows[r].count <= MAX(ti, ai)) continue;
                    total++;
                    Track *k = [self findTitle:rows[r][ti] artist:ai < 0 ? @"" : rows[r][ai]];
                    if (k && ![paths containsObject:k.path]) [paths addObject:k.path];
                }
            } else {
                for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
                    NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                    if (!line.length || [line hasPrefix:@"#"]) continue;
                    total++;
                    NSString *name = [line stringByReplacingOccurrencesOfString:@"\\" withString:@"/"].lastPathComponent;
                    for (Track *k in PL.library)
                        if ([k.path.lastPathComponent caseInsensitiveCompare:name] == NSOrderedSame) {
                            if (![paths containsObject:k.path]) [paths addObject:k.path];
                            break;
                        }
                }
            }
            NSString *list = rel.lastPathComponent.stringByDeletingPathExtension;
            if (paths.count) PL.lists[list] = paths;
            [report appendFormat:@"%@: %lu of %lu songs\n", list, (unsigned long)paths.count, (unsigned long)total];
        }
    }
    [PL saveLists]; [self refresh];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Import" message:report.length ? report : @"No .csv or .m3u files found." preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)longPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan || [self showingNames]) return;
    NSIndexPath *ip = [_table indexPathForRowAtPoint:[g locationInView:_table]];
    if (!ip) return;
    [_search resignFirstResponder];
    Track *t = _shown[ip.row]; NSString *path = t.path;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:t.title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:@"Play next" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [PL enqueue:t next:YES]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Add to queue" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [PL enqueue:t next:NO]; }]];
    for (NSString *n in [PL.lists.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
        [a addAction:[UIAlertAction actionWithTitle:[@"Add to " stringByAppendingString:n] style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self add:path to:n]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"New playlist…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self newPlaylistWith:path]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = _table;
    a.popoverPresentationController.sourceRect = [_table rectForRowAtIndexPath:ip];
    [self presentViewController:a animated:YES completion:nil];
}
- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip {
    return _seg.selectedSegmentIndex == 2 && !([self showingNames] && ip.row == 0);
}
- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style != UITableViewCellEditingStyleDelete) return;
    if ([self showingNames]) [PL.lists removeObjectForKey:_names[ip.row - 1]];
    else {
        NSMutableArray<NSString *> *items = [PL.lists[_openList] mutableCopy];
        [items removeObject:_shown[ip.row].path]; PL.lists[_openList] = items;
    }
    [PL saveLists]; [self refresh];
}
- (NSArray<NSString *> *)sectionIndexTitlesForTableView:(UITableView *)tv {
    if (_seg.selectedSegmentIndex == 2 || _search.text.length || !_shown.count) return nil;
    NSMutableArray<NSString *> *letters = [NSMutableArray arrayWithObject:@"#"];
    for (unichar c = 'A'; c <= 'Z'; c++) [letters addObject:[NSString stringWithFormat:@"%C", c]];
    return letters;
}
- (NSInteger)tableView:(UITableView *)tv sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)index {
    if (!_shown.count) return NSNotFound;
    NSUInteger row = 0;
    while (row + 1 < _shown.count && [letterFor(_shown[row].title) compare:title] == NSOrderedAscending) row++;
    [tv scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0] atScrollPosition:UITableViewScrollPositionTop animated:NO];
    return NSNotFound;  // already scrolled; the list is a single section
}
- (void)openPlayer { [self.navigationController pushViewController:[NowPlayingVC new] animated:YES]; }
- (void)miniToggle { [PL toggle]; }
- (void)shuffleAll {
    if (!_shown.count) return;
    PL.shuffleOn = YES; [PL playQueue:_shown index:arc4random_uniform((uint32_t)_shown.count)]; [self openPlayer];
}
@end

// ---------- App ----------
@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    [PL scanLibrary];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[LibraryVC new]];
    nav.navigationBarHidden = YES;
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.backgroundColor = UIColor.blackColor;
    self.window.rootViewController = nav; [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class)); }
}
