//
//  DPTag.m
//  tagmaster
//
//  Created by David Poll on 3/15/12.
//  Copyright (c) 2012 DepollSoft. All rights reserved.
//

#import "DPTag.h"
#import "DPTagXMLParser.h"
#import "DPFileCache.h"
#import "DPUtils+Subscripts.h"
#import "DPUtils+NSString.h"
#import "DPTrack.h"
#import "DPAccidental.h"
#import <objc/runtime.h>

const int APP_VERSION = 1;
NSString *const API_URI_STRING = @"https://www.barbershoptags.com/api.php?client=TagMaster&";

@implementation DPTag

@synthesize allPartsTrackUri;
@synthesize alternativeTitle;
@synthesize appVersion;
@synthesize arranger;
@synthesize arrangerWebsite;
@synthesize baritoneTrackUri;
@synthesize bassTrackUri;
@synthesize notes;
@synthesize parts;
@synthesize tagId;
@synthesize title;
@synthesize lyrics;
@synthesize posted;
@synthesize rating;
@synthesize sungBy;
@synthesize videos;
@synthesize tagType;
@synthesize teacher;
@synthesize version;
@synthesize provider;
@synthesize sungYear;
@synthesize writtenKey;
@synthesize notationUri;
@synthesize leadTrackUri;
@synthesize yearArranged;
@synthesize downloadCount;
@synthesize lastRefreshed;
@synthesize sheetMusicUri;
@synthesize sungByWebsite;
@synthesize teachingVideo;
@synthesize tenorTrackUri;
@synthesize other1TrackUri;
@synthesize other2TrackUri;
@synthesize other3TrackUri;
@synthesize other4TrackUri;
@synthesize teacherWebsite;
@synthesize providerWebsite;
@synthesize recordingMethod;
@synthesize classicTagNumber;
@synthesize learningTrackQuartet;
@synthesize learningTrackQuartetWebsite;

- (id)init {
    if (self = [super init]) {
        self.appVersion = APP_VERSION;
    }
    return self;
}

+ (NSString *)cacheKeyForId:(int)tagId {
    return [NSString stringWithFormat:@"DPTag.%d", tagId];
}

- (NSString *)cacheKey {
    return [DPTag cacheKeyForId:self.tagId];
}

/// Tags already read this run, by id. Rows load tags on background tasks while a sign-in's
/// prefetch caches them on another thread, so every access holds the dictionary's lock.
+ (NSMutableDictionary *)tagCache {
    static NSMutableDictionary *tagCache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tagCache = [NSMutableDictionary dictionary];
    });
    return tagCache;
}

+ (DPTag *)queryById:(int)tagId {
    return [self queryByIds:@[@(tagId)]].firstObject;
}

+ (NSArray<DPTag *> *)queryByIds:(NSArray<NSNumber *> *)tagIds {
    return [self queryByIds:tagIds cache:NO];
}


+ (NSArray<DPTag *> *)queryByIds:(NSArray<NSNumber *> *)tagIds cache:(BOOL)cache {
    static NSMutableArray<NSArray<NSNumber *> *> *ongoing;
    static NSMutableDictionary<NSValue *, NSArray<DPTag *> *> *results;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ongoing = [NSMutableArray array];
        results = [NSMutableDictionary dictionary];
    });
    tagIds = [NSArray arrayWithArray:tagIds];
    NSValue *tagIdsPointer = [NSValue valueWithPointer:(__bridge const void * _Nullable)(tagIds)];
    @synchronized (ongoing) {
        [ongoing addObject:tagIds];
    }
    [NSThread sleepForTimeInterval:0.1];
    NSMutableArray<NSArray<NSNumber *> *> *allQueries;
    @synchronized (ongoing) {
        allQueries = [NSMutableArray arrayWithArray:ongoing];
        [ongoing removeAllObjects];
    }
    if (allQueries.count > 0) {
        NSMutableArray<NSNumber *> *allTagIds = [NSMutableArray array];
        for (NSArray<NSNumber *> *queryIds in allQueries) {
            [allTagIds addObjectsFromArray:queryIds];
        }
        NSMutableString *builtString = [NSMutableString stringWithString:API_URI_STRING];
        NSString *tagIdsCombined = [allTagIds componentsJoinedByString:@"|"];
        [builtString appendFormat:@"id=%@&n=%lu", [tagIdsCombined stringByURLEncoding], (unsigned long)allTagIds.count];
        NSURL *url = [NSURL URLWithString:builtString];
        DPTagXMLParser *parser = [[DPTagXMLParser alloc] init];
        NSArray *parseResult = [parser parseWithUrl:url];
        DPTagQueryResult *queryResult = [parseResult.firstObject isKindOfClass:[DPTagQueryResult class]]
            ? parseResult.firstObject
            : nil;

        @synchronized (results) {
            for (NSArray<NSNumber *> *queryIds in allQueries) {
                NSMutableArray<DPTag *> *tags = [NSMutableArray array];
                for (DPTag *tag in queryResult.tags ?: @[]) {
                    if ([queryIds containsObject:[NSNumber numberWithInt:tag.tagId]]) {
                        [tags addObject:tag];
                    }
                }
                results[[NSValue valueWithPointer:(__bridge const void * _Nullable)(queryIds)]] = tags;
            }
        }
    }
    
    NSArray<DPTag *> *tags = nil;
    while (!tags) {
        @synchronized (results) {
            tags = results[tagIdsPointer];
            if (tags) {
                [results removeObjectForKey:tagIdsPointer];
            }
        }
        if (!tags) {
            [NSThread sleepForTimeInterval:0.01];
        }
    }
        
    if (cache) {
        for (DPTag *tag in tags) {
            [tag cache];
        }
    }
    
    return tags;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"{Tag id: %d Title: %@}", self.tagId, self.title];
}

+ (void)clearCache {
    // TODO: implement
}

+ (long)getCurrentCacheSize {
    // TODO: implement
    return 0;
}

+ (DPTag *)loadTagById:(int)tagId {
    return [DPTag loadTagById:tagId refresh:NO];
}

+ (DPTag *)loadTagById:(int)tagId refresh:(BOOL)refresh {
    if (!refresh) {
        DPTag *cached = [self loadFromCache:tagId];
        if (cached) {
            return cached;
        }
    }
    
    DPTag *foundTag = [self queryById:tagId];
    [foundTag cache];
    return foundTag;
}

+ (DPTag *)loadFromCache:(int)tagId {
    NSMutableDictionary *tagCache = self.tagCache;
    @synchronized (tagCache) {
        DPTag *cached = tagCache[@(tagId)];
        if (cached) {
            return cached;
        }
    }
    DPTag *cachedTag = [DPFileCache readObjectForKey:[self cacheKeyForId:tagId]];
    if (cachedTag && cachedTag.appVersion == APP_VERSION) {
        @synchronized (tagCache) {
            // A fetch may have cached a fresher copy while the file was read; keep it.
            DPTag *fresher = tagCache[@(tagId)];
            if (fresher) {
                return fresher;
            }
            tagCache[@(tagId)] = cachedTag;
        }
        return cachedTag;
    }
    return nil;
}

+ (DPTagQueryResult *)query:(NSString *)query {
    return [DPTag query:query numberOfResults:10];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults {
    return [DPTag query:query numberOfResults:numberOfResults start:0];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:nil];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:nil];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:nil];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:sheetMusic collection:DPTagCollectionNone];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic collection:(enum DPTagCollection)tagCollection {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:sheetMusic collection:tagCollection sortBy:DPTagSortNone];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic collection:(enum DPTagCollection)tagCollection sortBy:(enum DPTagSortOptions)sortBy {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:sheetMusic collection:tagCollection sortBy:sortBy minimumRating:nil];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic collection:(enum DPTagCollection)tagCollection sortBy:(enum DPTagSortOptions)sortBy minimumRating:(NSNumber *)minimumRating {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:sheetMusic collection:tagCollection sortBy:sortBy minimumRating:minimumRating minimumDownloads:nil];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic collection:(enum DPTagCollection)tagCollection sortBy:(enum DPTagSortOptions)sortBy minimumRating:(NSNumber *)minimumRating minimumDownloads:(NSNumber *)minimumDownloads {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:sheetMusic collection:tagCollection sortBy:sortBy minimumRating:minimumRating minimumDownloads:minimumDownloads cache:NO];
}

+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic collection:(enum DPTagCollection)tagCollection sortBy:(enum DPTagSortOptions)sortBy minimumRating:(NSNumber *)minimumRating minimumDownloads:(NSNumber *)minimumDownloads cache:(BOOL)cache {
    return [DPTag query:query numberOfResults:numberOfResults start:start parts:parts learningTracks:learningTracks sheetMusic:sheetMusic collection:tagCollection sortBy:sortBy minimumRating:minimumRating minimumDownloads:minimumDownloads cache:cache fieldList:@"id,Title,AltTitle,Rating,Posted,Downloaded,SheetMusic,AllParts,Bass,Bari,Lead,Tenor,Other1,Other2,Other3,Other4"];
}
+ (DPTagQueryResult *)query:(NSString *)query numberOfResults:(int)numberOfResults start:(int)start parts:(NSNumber *)parts learningTracks:(NSNumber *)learningTracks sheetMusic:(NSNumber *)sheetMusic collection:(enum DPTagCollection)tagCollection sortBy:(enum DPTagSortOptions)sortBy minimumRating:(NSNumber *)minimumRating minimumDownloads:(NSNumber *)minimumDownloads cache:(BOOL)cache fieldList:(NSString *)fieldList {
    NSMutableString *builtString = [NSMutableString stringWithString:API_URI_STRING];
    [builtString appendFormat:@"n=%d", numberOfResults];
    if (fieldList) {
        [builtString appendFormat:@"&fldlist=%@", fieldList];
    }
    [builtString appendFormat:@"&start=%d", start + 1];
    if (query && [[query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] length]) {
        [builtString appendFormat:@"&q=%@", [query stringByURLEncoding]];
    }
    if (parts) {
        [builtString appendFormat:@"&Parts=%@", parts];
    }
    if (learningTracks) {
        [builtString appendFormat:@"&Learning=%@", [learningTracks boolValue] ? @"Yes" : @"No"];
    }
    if (sheetMusic) {
        [builtString appendFormat:@"&SheetMusic=%@", [sheetMusic boolValue] ? @"Yes" : @"No"];
    }
    if (sortBy) {
        [builtString appendString:@"&Sortby="];
        switch (sortBy) {
            case DPTagSortNone:
                break;
            case DPTagSortClassic:
                [builtString appendString:@"Classic"];
                tagCollection = DPTagCollectionClassicTags;
                break;
            case DPTagSortDownloaded:
                [builtString appendString:@"Downloaded"];
                break;
            case DPTagSortPosted:
                [builtString appendString:@"Posted"];
                break;
            case DPTagSortRating:
                [builtString appendString:@"Rating"];
                break;
            case DPTagSortTitle:
                [builtString appendString:@"Title"];
                break;
        }
    }
    if (tagCollection) {
        [builtString appendString:@"&Collection="];
        switch (tagCollection) {
            case DPTagCollectionNone:
                break;
            case DPTagCollectionClassicTags:
                [builtString appendString:@"classic"];
                break;
            case DPTagCollectionEasyTags:
                [builtString appendString:@"easy"];
                break;
        }
    }
    if (minimumRating) {
        [builtString appendFormat:@"&MinRating=%@", minimumRating];
    }
    if (minimumDownloads) {
        [builtString appendFormat:@"&MinDownloaded=%@", minimumDownloads];
    }
    NSURL *url = [NSURL URLWithString:builtString];
    DPTagXMLParser *parser = [[DPTagXMLParser alloc] init];
    NSArray *parseResult = [parser parseWithUrl:url];
    DPTagQueryResult *queryResult = [parseResult.firstObject isKindOfClass:[DPTagQueryResult class]]
        ? parseResult.firstObject
        : [[DPTagQueryResult alloc] init];
    queryResult.failed = ![parseResult.firstObject isKindOfClass:[DPTagQueryResult class]];
    queryResult.start = start;
    if (!queryResult.tags) {
        queryResult.tags = @[];
    }

    if (cache) {
        for (DPTag *tag in queryResult.tags) {
            [tag cache];
        }
    }
    
    return queryResult;
}

- (void)cache {
    NSMutableDictionary *tagCache = DPTag.tagCache;
    @synchronized (tagCache) {
        tagCache[@(self.tagId)] = self;
    }
    [DPFileCache writeObject:self forKey:self.cacheKey];
}

- (NSArray *)tracks {
    static char key;
    NSMutableArray *arr = objc_getAssociatedObject(self, &key);
    if (!arr) {
        arr = [NSMutableArray array];
        if (self.allPartsTrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"All Parts" source:self.allPartsTrackUri]];
        }
        if (self.tenorTrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Tenor" source:self.tenorTrackUri]];
        }
        if (self.leadTrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Lead" source:self.leadTrackUri]];
        }
        if (self.baritoneTrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Baritone" source:self.baritoneTrackUri]];
        }
        if (self.bassTrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Bass" source:self.bassTrackUri]];
        }
        if (self.other1TrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Other 1" source:self.other1TrackUri]];
        }
        if (self.other2TrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Other 2" source:self.other2TrackUri]];
        }
        if (self.other3TrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Other 3" source:self.other3TrackUri]];
        }
        if (self.other4TrackUri) {
            [arr addObject:[DPTrack trackWithTitle:@"Other 4" source:self.other4TrackUri]];
        }
        objc_setAssociatedObject(self, &key, arr, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return arr;
}

- (NSURL *)tagUri {
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://tags.depoll.com/tag.php?id=%d", self.tagId]];
}

- (DPNote *)keyNote {
    NSString *key = [self.writtenKey.uppercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!key.length) return nil;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:@"^(?:(MAJOR|MINOR)(?:\\s*:\\s*|\\s+))?([A-G])([B#♭♯]?)(?:\\s*(?::\\s*)?(MAJOR|MINOR))?\\s*:?$"
                                                           options:0 error:nil];
    });
    NSTextCheckingResult *match = [pattern firstMatchInString:key options:0 range:NSMakeRange(0, key.length)];
    // The catalog uses both “Major:Bb” and “Bb Major”, never a mode on both sides.
    if (!match || ([match rangeAtIndex:1].length && [match rangeAtIndex:4].length)) return nil;
    NSString *name = [key substringWithRange:[match rangeAtIndex:2]];
    NSString *symbol = [key substringWithRange:[match rangeAtIndex:3]];
    BOOL sharp = [symbol isEqualToString:@"#"] || [symbol isEqualToString:@"♯"];
    DPAccidental *accidental = [DPAccidental enumWithInt:symbol.length == 0 ? Natural : (sharp ? Sharp : Flat)];
    return [DPNote findNoteWithName:name accidental:accidental octave:4];
}

- (void)rate:(NSUInteger)r {
    NSString *ratingPattern = @"https://www.barbershoptags.com/api.php?client=TagMaster&action=rate&id=%d&rating=%d";
    NSURL *ratingURL = [NSURL URLWithString:[NSString stringWithFormat:ratingPattern, self.tagId, r]];
    NSError *error = nil;
    NSData *response = [DPRemoteLocation dataWithContentsOfURL:ratingURL error:&error];
    // The catalog also reports rejected ratings in the body of a successful HTTP response.
    NSString *body = response ? [[NSString alloc] initWithData:response encoding:NSUTF8StringEncoding] : nil;
    NSString *line = [body componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject;
    NSString *status = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (error || ![status.lowercaseString isEqualToString:@"ok"]) {
        [NSException raise:@"RatingUnavailable" format:@"Unable to submit rating"];
    }
}

@end
