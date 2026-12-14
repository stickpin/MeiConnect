#import "MeiRDPClient.h"

// CoreFoundation has its own REFIID; WinPR's copy gets another name here.
#define REFIID WINPR_REFIID
#include <freerdp/freerdp.h>
#include <freerdp/addin.h>
#include <freerdp/channels/channels.h>
#include <freerdp/channels/cliprdr.h>
#include <freerdp/channels/disp.h>
#include <freerdp/client.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/client/disp.h>
#include <freerdp/codec/color.h>
#include <freerdp/error.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/graphics.h>
#include <freerdp/input.h>
#include <freerdp/locale/keyboard.h>
#include <freerdp/scancode.h>
#include <freerdp/settings.h>
#include <winpr/input.h>
#include <winpr/synch.h>
#include <winpr/user.h>
#include <winpr/wlog.h>

@implementation MeiRDPConfiguration
@end

@interface MeiRDPCertificate ()
@property (copy, readwrite) NSString *subject;
@property (copy, readwrite) NSString *issuer;
@property (copy, readwrite) NSString *fingerprint;
@end

@implementation MeiRDPCertificate
@end

typedef struct {
    rdpClientContext common;
    /// Unretained: the client outlives its context.
    __unsafe_unretained MeiRDPClient *client;
} MeiContext;

/// FreeRDP allocates pointers with this size, so each carries its own image.
typedef struct {
    rdpPointer base;
    CGImageRef image;
} MeiPointer;

@interface MeiRDPClient () {
@public
    MeiRDPConfiguration *_configuration;
    DWORD _keyboardLayout;

    /// Guards `_context` and `_stopped` against the connection ending meanwhile.
    NSLock *_stateLock;
    rdpContext *_context;
    BOOL _stopped;
    dispatch_semaphore_t _certificateAnswered;

    /// Sends everything the user does, in order and off the main thread.
    /// `_connected`, `_disp` and `_cliprdr` are only used on this queue.
    dispatch_queue_t _outQueue;
    BOOL _connected;
    DispClientContext *_disp;
    CliprdrClientContext *_cliprdr;
    BOOL _dispReady;
    BOOL _clipboardReady;
    uint32_t _wantedWidth, _wantedHeight;
    NSString *_offeredText;

    /// Guards the picture, which the connection's thread writes and the main thread reads.
    NSLock *_frameLock;
    uint8_t *_frame;
    size_t _frameWidth, _frameHeight;
    BOOL _frameAnnounced;
}
- (BOOL)resizeFrameToGdi:(rdpGdi *)gdi;
- (void)copyDirtyPixels:(rdpGdi *)gdi;
- (BOOL)askAboutCertificateWithSubject:(const char *)subject issuer:(const char *)issuer fingerprint:(const char *)fingerprint;
- (void)tellDelegate:(void (^)(id<MeiRDPClientDelegate> delegate))block;
- (void)dispConnected:(DispClientContext *)disp;
- (void)cliprdrConnected:(CliprdrClientContext *)cliprdr;
- (void)channelGone:(void *)interface;
- (void)sendFormatList;
@end

static MeiRDPClient *ClientOf(rdpContext *context) { return ((MeiContext *)context)->client; }

static NSString *StringOf(const char *text) {
    return (text ? [NSString stringWithUTF8String:text] : nil) ?: @"";
}

#pragma mark - Picture

static BOOL BeginPaint_(rdpContext *context) {
    context->gdi->primary->hdc->hwnd->invalid->null = TRUE;
    context->gdi->primary->hdc->hwnd->ninvalid = 0;
    return TRUE;
}

static BOOL EndPaint_(rdpContext *context) {
    HGDI_WND hwnd = context->gdi->primary->hdc->hwnd;
    if (!hwnd->invalid->null) [ClientOf(context) copyDirtyPixels:context->gdi];
    return TRUE;
}

static BOOL DesktopResize_(rdpContext *context) {
    const UINT32 width = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopWidth);
    const UINT32 height = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopHeight);
    if (!gdi_resize(context->gdi, width, height)) return FALSE;
    return [ClientOf(context) resizeFrameToGdi:context->gdi];
}

#pragma mark - Pointer

static BOOL PointerNew(rdpContext *context, rdpPointer *pointer) {
    const size_t stride = (size_t)pointer->width * 4;
    NSMutableData *pixels = [NSMutableData dataWithLength:stride * pointer->height];
    if (!freerdp_image_copy_from_pointer_data(pixels.mutableBytes, PIXEL_FORMAT_RGBA32, (UINT32)stride, 0, 0,
                                              pointer->width, pointer->height, pointer->xorMaskData,
                                              pointer->lengthXorMask, pointer->andMaskData, pointer->lengthAndMask,
                                              pointer->xorBpp, &context->gdi->palette))
        return FALSE;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    ((MeiPointer *)pointer)->image =
        CGImageCreate(pointer->width, pointer->height, 8, 32, stride, space,
                      (CGBitmapInfo)kCGImageAlphaLast, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return TRUE;
}

static void PointerFree(rdpContext *context, rdpPointer *pointer) {
    CGImageRelease(((MeiPointer *)pointer)->image);
    ((MeiPointer *)pointer)->image = NULL;
}

static BOOL PointerSet(rdpContext *context, rdpPointer *pointer) {
    CGImageRef image = ((MeiPointer *)pointer)->image;
    if (!image) return TRUE;
    MeiRDPClient *client = ClientOf(context);
    const CGFloat scale = client->_configuration.scalePercent / 100.0;
    const NSSize size = NSMakeSize(pointer->width / scale, pointer->height / scale);
    const NSPoint hotSpot = NSMakePoint(pointer->xPos / scale, pointer->yPos / scale);
    NSCursor *cursor = [[NSCursor alloc] initWithImage:[[NSImage alloc] initWithCGImage:image size:size] hotSpot:hotSpot];
    [client tellDelegate:^(id<MeiRDPClientDelegate> delegate) { [delegate rdpClient:client didChangeCursor:cursor]; }];
    return TRUE;
}

static BOOL PointerSetNull(rdpContext *context) {
    MeiRDPClient *client = ClientOf(context);
    NSImage *empty = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];
    NSCursor *cursor = [[NSCursor alloc] initWithImage:empty hotSpot:NSZeroPoint];
    [client tellDelegate:^(id<MeiRDPClientDelegate> delegate) { [delegate rdpClient:client didChangeCursor:cursor]; }];
    return TRUE;
}

static BOOL PointerSetDefault(rdpContext *context) {
    MeiRDPClient *client = ClientOf(context);
    [client tellDelegate:^(id<MeiRDPClientDelegate> delegate) {
        [delegate rdpClient:client didChangeCursor:NSCursor.arrowCursor];
    }];
    return TRUE;
}

/// The server may ask to move the mouse; moving the Mac's own pointer would only be confusing.
static BOOL PointerSetPosition(rdpContext *context, UINT32 x, UINT32 y) { return TRUE; }

#pragma mark - Connection callbacks

static void ChannelConnected(void *ctx, const ChannelConnectedEventArgs *e) {
    if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0)
        [ClientOf(ctx) dispConnected:(DispClientContext *)e->pInterface];
    else if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0)
        [ClientOf(ctx) cliprdrConnected:(CliprdrClientContext *)e->pInterface];
    else
        freerdp_client_OnChannelConnectedEventHandler(ctx, e);
}

static void ChannelDisconnected(void *ctx, const ChannelDisconnectedEventArgs *e) {
    if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0 || strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0)
        [ClientOf(ctx) channelGone:e->pInterface];
    else
        freerdp_client_OnChannelDisconnectedEventHandler(ctx, e);
}

static BOOL PreConnect_(freerdp *instance) {
    rdpSettings *settings = instance->context->settings;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMajorType, OSMAJORTYPE_MACINTOSH)) return FALSE;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMinorType, OSMINORTYPE_MACINTOSH)) return FALSE;
    return PubSub_SubscribeChannelConnected(instance->context->pubSub, ChannelConnected) >= 0 &&
           PubSub_SubscribeChannelDisconnected(instance->context->pubSub, ChannelDisconnected) >= 0;
}

static BOOL PostConnect_(freerdp *instance) {
    rdpContext *context = instance->context;
    if (!gdi_init(instance, PIXEL_FORMAT_BGRX32)) return FALSE;
    if (![ClientOf(context) resizeFrameToGdi:context->gdi]) return FALSE;

    rdpPointer pointer = { 0 };
    pointer.size = sizeof(MeiPointer);
    pointer.New = PointerNew;
    pointer.Free = PointerFree;
    pointer.Set = PointerSet;
    pointer.SetNull = PointerSetNull;
    pointer.SetDefault = PointerSetDefault;
    pointer.SetPosition = PointerSetPosition;
    graphics_register_pointer(context->graphics, &pointer);

    context->update->BeginPaint = BeginPaint_;
    context->update->EndPaint = EndPaint_;
    context->update->DesktopResize = DesktopResize_;
    return TRUE;
}

static void PostDisconnect_(freerdp *instance) {
    PubSub_UnsubscribeChannelConnected(instance->context->pubSub, ChannelConnected);
    PubSub_UnsubscribeChannelDisconnected(instance->context->pubSub, ChannelDisconnected);
    gdi_free(instance);
}

/// The user was asked before connecting. A server without network-level authentication can
/// still show its own sign-in screen, so only that case goes on without a password.
static BOOL Authenticate_(freerdp *instance, char **username, char **password, char **domain, rdp_auth_reason reason) {
    return reason == AUTH_TLS || reason == AUTH_RDP;
}

/// 2 accepts for this connection only: MeiConnect remembers trusted certificates itself.
static DWORD VerifyCertificate_(freerdp *instance, const char *host, UINT16 port, const char *commonName,
                                const char *subject, const char *issuer, const char *fingerprint, DWORD flags) {
    return [ClientOf(instance->context) askAboutCertificateWithSubject:subject issuer:issuer fingerprint:fingerprint] ? 2 : 0;
}

static DWORD VerifyChangedCertificate_(freerdp *instance, const char *host, UINT16 port, const char *commonName,
                                       const char *subject, const char *issuer, const char *fingerprint,
                                       const char *oldSubject, const char *oldIssuer, const char *oldFingerprint,
                                       DWORD flags) {
    return [ClientOf(instance->context) askAboutCertificateWithSubject:subject issuer:issuer fingerprint:fingerprint] ? 2 : 0;
}

static int LogonErrorInfo_(freerdp *instance, UINT32 data, UINT32 type) { return 1; }

static BOOL ClientNew_(freerdp *instance, rdpContext *context) {
    instance->PreConnect = PreConnect_;
    instance->PostConnect = PostConnect_;
    instance->PostDisconnect = PostDisconnect_;
    instance->AuthenticateEx = Authenticate_;
    instance->VerifyCertificateEx = VerifyCertificate_;
    instance->VerifyChangedCertificateEx = VerifyChangedCertificate_;
    instance->LogonErrorInfo = LogonErrorInfo_;
    return TRUE;
}

#pragma mark - Clipboard callbacks (text only)

static MeiRDPClient *ClipClient(CliprdrClientContext *cliprdr) { return (__bridge MeiRDPClient *)cliprdr->custom; }

static UINT ClipMonitorReady(CliprdrClientContext *cliprdr, const CLIPRDR_MONITOR_READY *ready) {
    CLIPRDR_GENERAL_CAPABILITY_SET general = { 0 };
    general.capabilitySetType = CB_CAPSTYPE_GENERAL;
    general.capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN;
    general.version = CB_CAPS_VERSION_2;
    general.generalFlags = CB_USE_LONG_FORMAT_NAMES;
    CLIPRDR_CAPABILITIES capabilities = { 0 };
    capabilities.cCapabilitiesSets = 1;
    capabilities.capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general;
    const UINT status = cliprdr->ClientCapabilities(cliprdr, &capabilities);
    MeiRDPClient *client = ClipClient(cliprdr);
    dispatch_async(client->_outQueue, ^{
        if (!client->_cliprdr) return;
        client->_clipboardReady = YES;
        [client sendFormatList];
    });
    return status;
}

static UINT ClipServerCapabilities(CliprdrClientContext *cliprdr, const CLIPRDR_CAPABILITIES *capabilities) {
    return CHANNEL_RC_OK;
}

/// Something was copied on the server. Fetch it when it is text.
static UINT ClipServerFormatList(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST *list) {
    CLIPRDR_FORMAT_LIST_RESPONSE response = { 0 };
    response.common.msgType = CB_FORMAT_LIST_RESPONSE;
    response.common.msgFlags = CB_RESPONSE_OK;
    const UINT status = cliprdr->ClientFormatListResponse(cliprdr, &response);
    if (status != CHANNEL_RC_OK) return status;
    for (UINT32 i = 0; i < list->numFormats; i++) {
        if (list->formats[i].formatId != CF_UNICODETEXT) continue;
        CLIPRDR_FORMAT_DATA_REQUEST request = { 0 };
        request.common.msgType = CB_FORMAT_DATA_REQUEST;
        request.requestedFormatId = CF_UNICODETEXT;
        return cliprdr->ClientFormatDataRequest(cliprdr, &request);
    }
    return CHANNEL_RC_OK;
}

static UINT ClipServerFormatListResponse(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST_RESPONSE *response) {
    return CHANNEL_RC_OK;
}

/// Something is being pasted on the server.
static UINT ClipServerDataRequest(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    MeiRDPClient *client = ClipClient(cliprdr);
    NSString *text;
    @synchronized(client) { text = client->_offeredText; }
    CLIPRDR_FORMAT_DATA_RESPONSE response = { 0 };
    response.common.msgType = CB_FORMAT_DATA_RESPONSE;
    NSMutableData *data = nil;
    if (text && request->requestedFormatId == CF_UNICODETEXT) {
        NSString *lines = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
            stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n"];
        data = [[lines dataUsingEncoding:NSUTF16LittleEndianStringEncoding] mutableCopy];
        [data increaseLengthBy:2]; // Ends with a zero character.
    }
    response.common.msgFlags = data ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
    response.common.dataLen = (UINT32)data.length;
    response.requestedFormatData = data.bytes;
    return cliprdr->ClientFormatDataResponse(cliprdr, &response);
}

static UINT ClipServerDataResponse(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_DATA_RESPONSE *response) {
    if (!(response->common.msgFlags & CB_RESPONSE_OK) || !response->requestedFormatData) return CHANNEL_RC_OK;
    NSData *data = [NSData dataWithBytes:response->requestedFormatData length:response->common.dataLen & ~1u];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF16LittleEndianStringEncoding];
    const NSRange end = [text rangeOfString:@"\0"];
    if (end.location != NSNotFound) text = [text substringToIndex:end.location];
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    if (text.length == 0) return CHANNEL_RC_OK;
    MeiRDPClient *client = ClipClient(cliprdr);
    [client tellDelegate:^(id<MeiRDPClientDelegate> delegate) { [delegate rdpClient:client didReceiveClipboardText:text]; }];
    return CHANNEL_RC_OK;
}

static UINT DispCaps(DispClientContext *disp, UINT32 maxMonitors, UINT32 areaA, UINT32 areaB) {
    MeiRDPClient *client = (__bridge MeiRDPClient *)disp->custom;
    dispatch_async(client->_outQueue, ^{
        if (!client->_disp) return;
        client->_dispReady = YES;
        if (client->_wantedWidth) [client resizeToWidth:client->_wantedWidth height:client->_wantedHeight];
    });
    return CHANNEL_RC_OK;
}

#pragma mark -

@implementation MeiRDPClient

- (instancetype)initWithConfiguration:(MeiRDPConfiguration *)configuration {
    if ((self = [super init])) {
        _configuration = configuration;
        _stateLock = [NSLock new];
        _frameLock = [NSLock new];
        _certificateAnswered = dispatch_semaphore_create(0);
        _outQueue = dispatch_queue_create("app.meiconnect.rdp.out", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc { free(_frame); }

- (void)tellDelegate:(void (^)(id<MeiRDPClientDelegate>))block {
    dispatch_async(dispatch_get_main_queue(), ^{
        id<MeiRDPClientDelegate> delegate = self.delegate;
        if (delegate) block(delegate);
    });
}

#pragma mark Connecting

- (void)start {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ WLog_SetLogLevel(WLog_GetRoot(), WLOG_FATAL); });
    // The keyboard layout can only be read on the main thread.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    _keyboardLayout = freerdp_keyboard_init(0);
#pragma clang diagnostic pop
    if (_keyboardLayout == 0) _keyboardLayout = 0x409; // US English

    NSThread *thread = [[NSThread alloc] initWithBlock:^{ [self run]; }];
    thread.name = @"MeiConnect RDP";
    thread.stackSize = 4 << 20;
    [thread start];
}

- (void)stop {
    [_stateLock lock];
    _stopped = YES;
    if (_context) freerdp_abort_connect_context(_context);
    [_stateLock unlock];
    dispatch_semaphore_signal(_certificateAnswered);
}

- (BOOL)configure:(rdpSettings *)s {
    MeiRDPConfiguration *c = _configuration;
    const BOOL clipboard = c.sharesClipboard;
    return freerdp_settings_set_string(s, FreeRDP_ConfigPath, c.configDirectory.fileSystemRepresentation) &&
           freerdp_settings_set_string(s, FreeRDP_ServerHostname, c.host.UTF8String) &&
           freerdp_settings_set_uint32(s, FreeRDP_ServerPort, c.port) &&
           freerdp_settings_set_string(s, FreeRDP_UserSpecifiedServerName, c.serverName.UTF8String) &&
           freerdp_settings_set_string(s, FreeRDP_Username, c.username.UTF8String) &&
           freerdp_settings_set_string(s, FreeRDP_Password, c.password.UTF8String) &&
           freerdp_settings_set_string(s, FreeRDP_Domain, c.domain.UTF8String) &&
           freerdp_settings_set_uint32(s, FreeRDP_DesktopWidth, c.width) &&
           freerdp_settings_set_uint32(s, FreeRDP_DesktopHeight, c.height) &&
           freerdp_settings_set_uint32(s, FreeRDP_DesktopScaleFactor, c.scalePercent) &&
           freerdp_settings_set_uint32(s, FreeRDP_DeviceScaleFactor, c.scalePercent > 100 ? 180 : 100) &&
           freerdp_settings_set_uint32(s, FreeRDP_ColorDepth, 32) &&
           freerdp_settings_set_uint32(s, FreeRDP_KeyboardLayout, _keyboardLayout) &&
           freerdp_settings_set_bool(s, FreeRDP_SoftwareGdi, TRUE) &&
           freerdp_settings_set_bool(s, FreeRDP_SupportGraphicsPipeline, TRUE) &&
           freerdp_settings_set_bool(s, FreeRDP_GfxH264, FALSE) &&
           freerdp_settings_set_bool(s, FreeRDP_GfxAVC444, FALSE) &&
           freerdp_settings_set_bool(s, FreeRDP_RemoteFxCodec, TRUE) &&
           freerdp_settings_set_bool(s, FreeRDP_AllowFontSmoothing, TRUE) &&
           freerdp_settings_set_bool(s, FreeRDP_NetworkAutoDetect, TRUE) &&
           freerdp_settings_set_uint32(s, FreeRDP_ConnectionType, CONNECTION_TYPE_AUTODETECT) &&
           freerdp_settings_set_bool(s, FreeRDP_SupportDisplayControl, TRUE) &&
           freerdp_settings_set_bool(s, FreeRDP_DynamicResolutionUpdate, TRUE) &&
           freerdp_settings_set_bool(s, FreeRDP_RedirectClipboard, clipboard) &&
           freerdp_settings_set_bool(s, FreeRDP_AudioPlayback, FALSE) &&
           freerdp_settings_set_bool(s, FreeRDP_AutoReconnectionEnabled, FALSE) &&
           [self shareFolders:s];
}

- (BOOL)shareFolders:(rdpSettings *)s {
    NSDictionary<NSString *, NSString *> *folders = _configuration.sharedFolders;
    if (folders.count == 0) return TRUE;
    for (NSString *name in [folders.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        const char *args[] = { name.UTF8String, folders[name].fileSystemRepresentation };
        RDPDR_DEVICE *device = freerdp_device_new(RDPDR_DTYP_FILESYSTEM, 2, args);
        if (!device) return FALSE;
        if (!freerdp_device_collection_add(s, device)) {
            freerdp_device_free(device);
            return FALSE;
        }
    }
    return freerdp_settings_set_bool(s, FreeRDP_DeviceRedirection, TRUE);
}

/// The whole life of the connection, on its own thread.
- (void)run {
    @autoreleasepool {
        RDP_CLIENT_ENTRY_POINTS entry = { 0 };
        entry.Version = RDP_CLIENT_INTERFACE_VERSION;
        entry.Size = sizeof(RDP_CLIENT_ENTRY_POINTS_V1);
        entry.ContextSize = sizeof(MeiContext);
        entry.ClientNew = ClientNew_;
        rdpContext *context = freerdp_client_context_new(&entry);
        if (!context) {
            [self endWithCode:FREERDP_ERROR_CONNECT_UNDEFINED];
            return;
        }
        ((MeiContext *)context)->client = self;

        UINT32 code = FREERDP_ERROR_CONNECT_UNDEFINED;
        if ([self configure:context->settings]) {
            freerdp_performance_flags_make(context->settings);
            [_stateLock lock];
            _context = context;
            const BOOL stopped = _stopped;
            [_stateLock unlock];
            if (!stopped) code = [self converse:context];
        }

        [_stateLock lock];
        _context = NULL;
        [_stateLock unlock];
        // Let a message that is being sent finish before its connection disappears.
        dispatch_sync(_outQueue, ^{
            self->_connected = NO;
            self->_disp = NULL;
            self->_cliprdr = NULL;
        });
        freerdp_disconnect(context->instance);
        freerdp_client_context_free(context);
        [self endWithCode:code];
    }
}

- (UINT32)converse:(rdpContext *)context {
    if (!freerdp_connect(context->instance)) {
        const UINT32 code = freerdp_get_last_error(context);
        return code ?: FREERDP_ERROR_CONNECT_FAILED;
    }
    [_stateLock lock];
    const BOOL stopped = _stopped;
    [_stateLock unlock];
    if (stopped) return FREERDP_ERROR_CONNECT_CANCELLED;
    dispatch_async(_outQueue, ^{ self->_connected = YES; });
    [self tellDelegate:^(id<MeiRDPClientDelegate> delegate) { [delegate rdpClientDidConnect:self]; }];

    BOOL lost = NO;
    while (!freerdp_shall_disconnect_context(context)) {
        @autoreleasepool {
            HANDLE events[MAXIMUM_WAIT_OBJECTS] = { 0 };
            const DWORD count = freerdp_get_event_handles(context, events, MAXIMUM_WAIT_OBJECTS);
            if (count == 0 || WaitForMultipleObjects(count, events, FALSE, INFINITE) == WAIT_FAILED ||
                !freerdp_check_event_handles(context)) {
                lost = YES;
                break;
            }
        }
    }
    const UINT32 code = freerdp_get_last_error(context);
    const UINT32 info = freerdp_error_info(context->instance);
    if (info != ERRINFO_SUCCESS) return MAKE_FREERDP_ERROR(ERRINFO, info);
    return code ?: (lost ? FREERDP_ERROR_CONNECT_TRANSPORT_FAILED : FREERDP_ERROR_SUCCESS);
}

- (void)endWithCode:(UINT32)code {
    BOOL signInFailed = NO;
    NSString *message;
    switch (code) {
    case FREERDP_ERROR_AUTHENTICATION_FAILED:
    case FREERDP_ERROR_CONNECT_LOGON_FAILURE:
    case FREERDP_ERROR_CONNECT_WRONG_PASSWORD:
        signInFailed = YES;
        message = @"The user name or password is not correct.";
        break;
    case FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS:
        signInFailed = YES;
        message = @"This server needs a user name and password.";
        break;
    case MAKE_FREERDP_ERROR(ERRINFO, ERRINFO_LOGOFF_BY_USER):
        message = @"You signed out.";
        break;
    case MAKE_FREERDP_ERROR(ERRINFO, ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION):
        message = @"Someone connected to this desktop from another computer.";
        break;
    case FREERDP_ERROR_SUCCESS:
        message = @"The session ended.";
        break;
    default:
        message = StringOf(freerdp_get_last_error_string(code));
        if (message.length == 0) message = StringOf(freerdp_get_last_error_name(code));
    }
    _stopped = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate rdpClient:self didEndWithCode:code message:message signInFailed:signInFailed];
    });
}

- (BOOL)askAboutCertificateWithSubject:(const char *)subject issuer:(const char *)issuer fingerprint:(const char *)fingerprint {
    MeiRDPCertificate *certificate = [MeiRDPCertificate new];
    certificate.subject = StringOf(subject);
    certificate.issuer = StringOf(issuer);
    certificate.fingerprint = StringOf(fingerprint);
    __block BOOL trusted = NO;
    dispatch_semaphore_t answered = _certificateAnswered;
    [self tellDelegate:^(id<MeiRDPClientDelegate> delegate) {
        [delegate rdpClient:self verifyCertificate:certificate reply:^(BOOL yes) {
            trusted = yes;
            dispatch_semaphore_signal(answered);
        }];
    }];
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
    [_stateLock lock];
    const BOOL stopped = _stopped;
    [_stateLock unlock];
    return trusted && !stopped;
}

#pragma mark Picture

- (BOOL)resizeFrameToGdi:(rdpGdi *)gdi {
    [_frameLock lock];
    free(_frame);
    _frameWidth = (size_t)gdi->width;
    _frameHeight = (size_t)gdi->height;
    _frame = calloc(_frameWidth * _frameHeight, 4);
    const BOOL ok = _frame != NULL;
    [_frameLock unlock];
    return ok;
}

- (void)copyDirtyPixels:(rdpGdi *)gdi {
    HGDI_RGN dirty = gdi->primary->hdc->hwnd->invalid;
    BOOL announce = NO;
    [_frameLock lock];
    if (_frame && gdi->primary_buffer) {
        const INT32 left = MAX(0, dirty->x), top = MAX(0, dirty->y);
        const INT32 right = MIN((INT32)MIN(_frameWidth, (size_t)gdi->width), dirty->x + dirty->w);
        const INT32 bottom = MIN((INT32)MIN(_frameHeight, (size_t)gdi->height), dirty->y + dirty->h);
        for (INT32 y = top; y < bottom && right > left; y++) {
            memcpy(_frame + ((size_t)y * _frameWidth + (size_t)left) * 4,
                   gdi->primary_buffer + (size_t)y * gdi->stride + (size_t)left * 4, (size_t)(right - left) * 4);
        }
        announce = !_frameAnnounced;
        _frameAnnounced = YES;
    }
    [_frameLock unlock];
    if (announce)
        [self tellDelegate:^(id<MeiRDPClientDelegate> delegate) { [delegate rdpClientDidUpdateFrame:self]; }];
}

- (CGImageRef)copyFrame {
    [_frameLock lock];
    _frameAnnounced = NO;
    const size_t width = _frameWidth, height = _frameHeight;
    NSData *pixels = _frame ? [NSData dataWithBytes:_frame length:width * height * 4] : nil;
    [_frameLock unlock];
    if (pixels.length == 0) return NULL;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(width, height, 8, 32, width * 4, space,
                                     (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}

#pragma mark Keyboard and mouse

- (void)send:(void (^)(rdpInput *input))block {
    dispatch_async(_outQueue, ^{
        if (self->_connected) block(self->_context->input);
    });
}

- (void)sendKeyCode:(uint16_t)keyCode down:(BOOL)down isRepeat:(BOOL)isRepeat {
    const DWORD vk = GetVirtualKeyCodeFromKeycode(keyCode, WINPR_KEYCODE_TYPE_APPLE);
    const DWORD scancode = GetVirtualScanCodeFromVirtualKeyCode(vk, WINPR_KBD_TYPE_IBM_ENHANCED);
    if ((scancode & 0xFF) == 0) return;
    [self send:^(rdpInput *input) { (void)freerdp_input_send_keyboard_event_ex(input, down, isRepeat, scancode); }];
}

- (void)sendFocusWithCapsLock:(BOOL)capsLock {
    // Num Lock stays on, since a Mac keypad always types digits.
    const UINT16 flags = KBD_SYNC_NUM_LOCK | (capsLock ? KBD_SYNC_CAPS_LOCK : 0);
    [self send:^(rdpInput *input) { (void)freerdp_input_send_focus_in_event(input, flags); }];
}

- (void)sendCtrlAltDelete {
    [self send:^(rdpInput *input) {
        const UINT32 keys[] = { RDP_SCANCODE_LCONTROL, RDP_SCANCODE_LMENU, RDP_SCANCODE_DELETE };
        for (int i = 0; i < 3; i++) (void)freerdp_input_send_keyboard_event_ex(input, TRUE, FALSE, keys[i]);
        for (int i = 2; i >= 0; i--) (void)freerdp_input_send_keyboard_event_ex(input, FALSE, FALSE, keys[i]);
    }];
}

- (void)sendMouseMoveToX:(uint16_t)x y:(uint16_t)y {
    [self send:^(rdpInput *input) { (void)freerdp_input_send_mouse_event(input, PTR_FLAGS_MOVE, x, y); }];
}

- (void)sendMouseButton:(MeiRDPMouseButton)button down:(BOOL)down x:(uint16_t)x y:(uint16_t)y {
    [self send:^(rdpInput *input) {
        UINT16 flags = 0;
        switch (button) {
        case MeiRDPMouseButtonLeft: flags = PTR_FLAGS_BUTTON1; break;
        case MeiRDPMouseButtonRight: flags = PTR_FLAGS_BUTTON2; break;
        case MeiRDPMouseButtonMiddle: flags = PTR_FLAGS_BUTTON3; break;
        case MeiRDPMouseButtonBack:
        case MeiRDPMouseButtonForward:
            flags = (button == MeiRDPMouseButtonBack ? PTR_XFLAGS_BUTTON1 : PTR_XFLAGS_BUTTON2) | (down ? PTR_XFLAGS_DOWN : 0);
            (void)freerdp_input_send_extended_mouse_event(input, flags, x, y);
            return;
        }
        (void)freerdp_input_send_mouse_event(input, flags | (down ? PTR_FLAGS_DOWN : 0), x, y);
    }];
}

- (void)sendWheel:(int)units horizontal:(BOOL)horizontal {
    [self send:^(rdpInput *input) {
        int left = units;
        while (left != 0) {
            // One event carries at most 255 units; negative values are 9-bit two's complement.
            const int step = MAX(-255, MIN(255, left));
            UINT16 flags = horizontal ? PTR_FLAGS_HWHEEL : PTR_FLAGS_WHEEL;
            flags |= step < 0 ? (PTR_FLAGS_WHEEL_NEGATIVE | ((0x100 + step) & 0xFF)) : step;
            (void)freerdp_input_send_mouse_event(input, flags, 0, 0);
            left -= step;
        }
    }];
}

#pragma mark Desktop size

- (void)dispConnected:(DispClientContext *)disp {
    disp->custom = (__bridge void *)self;
    disp->DisplayControlCaps = DispCaps;
    dispatch_async(_outQueue, ^{ self->_disp = disp; });
}

- (void)resizeToWidth:(uint32_t)width height:(uint32_t)height {
    dispatch_async(_outQueue, ^{
        self->_wantedWidth = width;
        self->_wantedHeight = height;
        if (!self->_disp || !self->_dispReady) return;
        [self->_frameLock lock];
        const BOOL same = self->_frameWidth == width && self->_frameHeight == height;
        [self->_frameLock unlock];
        if (same) return;
        DISPLAY_CONTROL_MONITOR_LAYOUT layout = { 0 };
        layout.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
        layout.Width = width;
        layout.Height = height;
        layout.DesktopScaleFactor = self->_configuration.scalePercent;
        layout.DeviceScaleFactor = self->_configuration.scalePercent > 100 ? 180 : 100;
        (void)self->_disp->SendMonitorLayout(self->_disp, 1, &layout);
    });
}

#pragma mark Clipboard

- (void)cliprdrConnected:(CliprdrClientContext *)cliprdr {
    cliprdr->custom = (__bridge void *)self;
    cliprdr->MonitorReady = ClipMonitorReady;
    cliprdr->ServerCapabilities = ClipServerCapabilities;
    cliprdr->ServerFormatList = ClipServerFormatList;
    cliprdr->ServerFormatListResponse = ClipServerFormatListResponse;
    cliprdr->ServerFormatDataRequest = ClipServerDataRequest;
    cliprdr->ServerFormatDataResponse = ClipServerDataResponse;
    dispatch_async(_outQueue, ^{ self->_cliprdr = cliprdr; });
}

- (void)channelGone:(void *)interface {
    dispatch_sync(_outQueue, ^{
        if (interface == self->_disp) { self->_disp = NULL; self->_dispReady = NO; }
        if (interface == self->_cliprdr) { self->_cliprdr = NULL; self->_clipboardReady = NO; }
    });
}

- (void)offerClipboardText:(NSString *)text {
    @synchronized(self) { _offeredText = [text copy]; }
    dispatch_async(_outQueue, ^{ [self sendFormatList]; });
}

/// On the out queue.
- (void)sendFormatList {
    if (!_cliprdr || !_clipboardReady) return;
    CLIPRDR_FORMAT format = { 0 };
    format.formatId = CF_UNICODETEXT;
    BOOL hasText;
    @synchronized(self) { hasText = _offeredText.length > 0; }
    CLIPRDR_FORMAT_LIST list = { 0 };
    list.common.msgType = CB_FORMAT_LIST;
    list.numFormats = hasText ? 1 : 0;
    list.formats = &format;
    (void)_cliprdr->ClientFormatList(_cliprdr, &list);
}

@end
