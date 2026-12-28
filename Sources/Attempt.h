#import <Foundation/Foundation.h>

/// Chạy một khối lệnh của hệ thống. Hệ thống từ chối (ném lỗi) thì trả về lý do thay vì làm văng app.
NSString * _Nullable MASAttempt(NS_NOESCAPE void (^ _Nonnull block)(void));
