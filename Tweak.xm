#import <substrate.h>
#import <sys/sysctl.h>
#import <version.h>
#import "Header.h"

extern "C" {
    BOOL UseVP9();
    BOOL AllVP9();
    int DecodeThreads();
    BOOL SkipLoopFilter();
    BOOL LoopFilterOptimization();
    BOOL RowThreading();
}

static BOOL isProblematicH264Format(id format) {
    if (![format respondsToSelector:@selector(height)]) return NO;
    if (![format respondsToSelector:@selector(bitrate)]) return NO;
    
    int height = (int)[format height];
    int bitrate = (int)[format bitrate];

    if (height == 1080 && bitrate > 4000000) {
        @try {
            if ([format respondsToSelector:@selector(itag)]) {
                int itag = [[format valueForKey:@"itag"] intValue];
                if (itag == 299 || itag == 137 || itag == 399) return YES;
            }
        } @catch (NSException *e) {}
        
        BOOL isH264 = NO;
        if ([format respondsToSelector:@selector(MIMEType)]) {
            id mimeType = [format MIMEType];
            if (mimeType && [[mimeType description] containsString:@"avc"]) isH264 = YES;
        }
        if (!isH264) {
            @try {
                id codec = [format valueForKey:@"codec"];
                if (codec && [[codec description] containsString:@"avc"]) isH264 = YES;
            } @catch (NSException *e) {}
        }
        if (!isH264) {
            @try {
                NSNumber *videoCodec = [format valueForKey:@"videoCodec"];
                if (videoCodec && [videoCodec intValue] == 7) isH264 = YES;
            } @catch (NSException *e) {}
        }
        return isH264;
    }
    return NO;
}

NSArray <MLFormat *> *filteredFormats(NSArray <MLFormat *> *formats) {
    if (!formats || formats.count == 0) return formats;
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:formats.count];
    for (id format in formats) {
        if (isProblematicH264Format(format)) continue;
        [filtered addObject:format];
    }
    return filtered.count > 0 ? filtered : formats;
}

static void hookFormatsBase(YTIHamplayerConfig *config) {
    if (!config) return;

    if ([config respondsToSelector:@selector(setDisableResolveOverlappingQualitiesByCodec:)])
        config.disableResolveOverlappingQualitiesByCodec = NO;
    
    YTIHamplayerStreamFilter *filter = config.streamFilter;
    if (!filter) return;

    filter.enableVideoCodecSplicing = YES; 
    
    filter.av1.maxArea = MAX_PIXELS;
    filter.av1.maxFps = MAX_FPS;
    filter.vp9.maxArea = MAX_PIXELS;
    filter.vp9.maxFps = MAX_FPS;
}

static void enableSoftwareDecoding(YTIHamplayerConfig *config) {
    if (!config) return;
    if ([config.videoAbrConfig respondsToSelector:@selector(setPreferSoftwareHdrOverHardwareSdr:)])
        config.videoAbrConfig.preferSoftwareHdrOverHardwareSdr = YES;
}

%hook MLABRPolicy
- (void)setFormats:(NSArray *)formats {
    YTIHamplayerConfig *config = [self valueForKey:@"_hamplayerConfig"];
    hookFormatsBase(config);
    enableSoftwareDecoding(config);
    %orig(filteredFormats(formats));
}
%end

%hook MLABRPolicyOld
- (void)setFormats:(NSArray *)formats {
    YTIHamplayerConfig *config = [self valueForKey:@"_hamplayerConfig"];
    hookFormatsBase(config);
    enableSoftwareDecoding(config);
    %orig(filteredFormats(formats));
}
%end

%hook MLABRPolicyNew
- (void)setFormats:(NSArray *)formats {
    YTIHamplayerConfig *config = [self valueForKey:@"_hamplayerConfig"];
    hookFormatsBase(config);
    enableSoftwareDecoding(config);
    %orig(filteredFormats(formats));
}
%end

%hook YTIHamplayerHotConfig
%new(i@:)
- (int)libvpxDecodeThreads { return DecodeThreads(); }
%new(B@:)
- (BOOL)libvpxRowThreading { return RowThreading(); }
%new(B@:)
- (BOOL)libvpxSkipLoopFilter { return SkipLoopFilter(); }
%new(B@:)
- (BOOL)libvpxLoopFilterOptimization { return LoopFilterOptimization(); }
%end

%hook YTColdConfig
- (BOOL)iosPlayerClientSharedConfigPopulateSwAv1MediaCapabilities { return NO; }
- (BOOL)iosPlayerClientSharedConfigDisableLibvpxDecoder { return NO; }
- (BOOL)iosPlayerClientSharedConfigPopulateHwAv1MediaCapabilities { return NO; }
%end

%hook YTHotConfig
- (BOOL)iosPlayerClientSharedConfigDisableServerDrivenAbr { return YES; }
- (BOOL)iosPlayerClientSharedConfigPostponeCabrPreferredFormatFiltering { return YES; }
- (BOOL)iosPlayerClientSharedConfigHamplayerPrepareVideoDecoderForAvsbdl { return YES; }
- (BOOL)iosPlayerClientSharedConfigHamplayerAlwaysEnqueueDecodedSampleBuffersToAvsbdl { return YES; }
%end

%hook HAMDefaultABRPolicy
- (id)getSelectableFormatDataAndReturnError:(NSError **)error {
    [self setValue:@(NO) forKey:@"_postponePreferredFormatFiltering"];
    return filteredFormats(%orig);
}
- (void)setFormats:(NSArray *)formats {
    [self setValue:@(YES) forKey:@"_postponePreferredFormatFiltering"];
    %orig(filteredFormats(formats));
}
%end

%hook MLHLSStreamSelector
- (void)didLoadHLSMasterPlaylist:(id)arg1 {
    %orig;
    MLHLSMasterPlaylist *playlist = [self valueForKey:@"_completeMasterPlaylist"];
    NSArray *remotePlaylists = [playlist remotePlaylists];
    [[self delegate] streamSelectorHasSelectableVideoFormats:remotePlaylists];
}
%end

%hook YTIIosOnesieHotConfig
%new(B@:)
- (BOOL)prepareVideoDecoder { return YES; }
%end

%group Spoofing
%hook UIDevice
- (NSString *)systemVersion { return @"15.8.5"; }
%end
%hook NSProcessInfo
- (NSOperatingSystemVersion)operatingSystemVersion {
    NSOperatingSystemVersion version;
    version.majorVersion = 15;
    version.minorVersion = 8;
    version.patchVersion = 5;
    return version;
}
%end
%hookf(int, sysctlbyname, const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (strcmp(name, "kern.osversion") == 0) {
        int ret = %orig;
        if (oldp) {
            strcpy((char *)oldp, IOS_BUILD);
            *oldlenp = strlen(IOS_BUILD);
        }
        return ret;
    }
    return %orig;
}
%end

%ctor {
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        DecodeThreadsKey: @6
    }];
    if (!UseVP9()) return;
    %init;
    if (!IS_IOS_OR_NEWER(iOS_15_0)) {
        %init(Spoofing);
    }
}
