#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// What to connect to, and how the desktop should look.
@interface MeiRDPConfiguration : NSObject
@property (copy) NSString *host;
@property uint16_t port;
/// The server's own name; differs from `host` when the connection goes through a local port.
@property (copy) NSString *serverName;
@property (copy) NSString *username;
@property (copy, nullable) NSString *domain;
@property (copy) NSString *password;
@property uint32_t width;
@property uint32_t height;
/// 100, or 200 for a sharp picture on Retina displays.
@property uint32_t scalePercent;
@property BOOL sharesClipboard;
/// Folders the server sees as drives: drive name to path.
@property (copy) NSDictionary<NSString *, NSString *> *sharedFolders;
/// Where FreeRDP may keep its own files.
@property (copy) NSString *configDirectory;
@end

/// The server certificate the user is asked about.
@interface MeiRDPCertificate : NSObject
@property (copy, readonly) NSString *subject;
@property (copy, readonly) NSString *issuer;
@property (copy, readonly) NSString *fingerprint;
@end

@class MeiRDPClient;

/// Every method is called on the main thread.
@protocol MeiRDPClientDelegate <NSObject>
- (void)rdpClientDidConnect:(MeiRDPClient *)client;
/// The picture changed; fetch it with `copyFrame`.
- (void)rdpClientDidUpdateFrame:(MeiRDPClient *)client;
- (void)rdpClient:(MeiRDPClient *)client didChangeCursor:(NSCursor *)cursor;
- (void)rdpClient:(MeiRDPClient *)client
    verifyCertificate:(MeiRDPCertificate *)certificate
                reply:(void (^)(BOOL trusted))reply;
- (void)rdpClient:(MeiRDPClient *)client didReceiveClipboardText:(NSString *)text;
/// `code` is a FreeRDP error code, 0 for a normal end. Called once; the client is finished.
- (void)rdpClient:(MeiRDPClient *)client didEndWithCode:(uint32_t)code message:(NSString *)message signInFailed:(BOOL)signInFailed;
@end

typedef NS_ENUM(NSInteger, MeiRDPMouseButton) {
    MeiRDPMouseButtonLeft,
    MeiRDPMouseButtonRight,
    MeiRDPMouseButtonMiddle,
    MeiRDPMouseButtonBack,
    MeiRDPMouseButtonForward,
};

/// One RDP connection. FreeRDP runs on its own thread; every method here returns at once.
@interface MeiRDPClient : NSObject
@property (weak) id<MeiRDPClientDelegate> delegate;

- (instancetype)initWithConfiguration:(MeiRDPConfiguration *)configuration;
- (instancetype)init NS_UNAVAILABLE;

/// Call on the main thread, once.
- (void)start;
- (void)stop;

/// The current picture, or nil before the first one.
- (nullable CGImageRef)copyFrame CF_RETURNS_RETAINED;

/// `keyCode` is the Mac virtual key code.
- (void)sendKeyCode:(uint16_t)keyCode down:(BOOL)down isRepeat:(BOOL)isRepeat NS_SWIFT_NAME(sendKey(_:down:isRepeat:));
/// Tells the server the lock keys' state when the desktop gets the keyboard.
- (void)sendFocusWithCapsLock:(BOOL)capsLock;
- (void)sendCtrlAltDelete;
- (void)sendMouseMoveToX:(uint16_t)x y:(uint16_t)y NS_SWIFT_NAME(sendMouseMove(x:y:));
- (void)sendMouseButton:(MeiRDPMouseButton)button down:(BOOL)down x:(uint16_t)x y:(uint16_t)y;
/// One notch is 120 units; positive scrolls up or right.
- (void)sendWheel:(int)units horizontal:(BOOL)horizontal;

/// Asks the server to change the desktop size. Servers before Windows 8.1 and 2012 R2 ignore it.
- (void)resizeToWidth:(uint32_t)width height:(uint32_t)height NS_SWIFT_NAME(resize(width:height:));

/// Offers text to the server's clipboard; the server fetches it when something is pasted there.
- (void)offerClipboardText:(NSString *)text;
@end

NS_ASSUME_NONNULL_END
