#import <UIKit/UIKit.h>

typedef void (^MFSVersionPickerCompletion)(NSDictionary *selectedVersion, BOOL copyLinkOnly);

@interface MFSVersionPickerViewController : UITableViewController

@property (nonatomic, copy) MFSVersionPickerCompletion completionHandler;
@property (nonatomic, copy, nullable) NSString *minimumOSVersion;
@property (nonatomic, copy, nullable) NSString *latestAppVersion;

- (instancetype)initWithVersions:(NSArray *)versions completion:(MFSVersionPickerCompletion)completion;

@end
