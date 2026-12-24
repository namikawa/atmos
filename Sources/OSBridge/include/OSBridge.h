#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// macOS の背景設定を扱う、非公開の AVFCapture.framework の窓口。
/// どの呼び出しも OS のサービスの返事を待つ同期処理で、待ち時間に上限がない。
/// クラスかメソッドの形が想定と違うときは、一度も呼ばずに失敗を返す。
@interface OSBackgroundDefaults : NSObject

+ (BOOL)checkAvailabilityWithError:(NSError **)error;

/// 値がないときも、サービスが失敗したときも、value は nil になる。
+ (BOOL)readValue:(id _Nullable __autoreleasing *_Nonnull)value
           forKey:(NSString *)key
            error:(NSError **)error;

/// nil を書くとキーが消える。
+ (BOOL)writeData:(nullable NSData *)data forKey:(NSString *)key error:(NSError **)error;

/// 返る画像の大きさは、指定した幅と高さに一致するとは限らない。
+ (nullable CVPixelBufferRef)imageForKey:(NSString *)key
                                   width:(int)width
                                  height:(int)height CF_RETURNS_NOT_RETAINED;

@end

NS_ASSUME_NONNULL_END
