#import "MFSRootViewController.h"
#import "MFSVersionPickerViewController.h"
#import "CoreServices.h"
#import <SystemConfiguration/SystemConfiguration.h>
#import <dlfcn.h>

@interface SKUIItemStateCenter : NSObject
+ (id)defaultCenter;
- (id)_newPurchasesWithItems:(id)items;
- (void)_performPurchases:(id)purchases hasBundlePurchase:(_Bool)purchase withClientContext:(id)context completionBlock:(id /* block */)block;
- (void)_performSoftwarePurchases:(id)purchases withClientContext:(id)context completionBlock:(id /* block */)block;
@end

@interface SKUIItem : NSObject
- (id)initWithLookupDictionary:(id)dictionary;
@end

@interface SKUIItemOffer : NSObject
- (id)initWithLookupDictionary:(id)dictionary;
@end

@interface SKUIClientContext : NSObject
+ (id)defaultContext;
@end

@interface SSAccount : NSObject
@property (nonatomic, strong) NSNumber *uniqueIdentifier;
@end

@interface SSAccountStore : NSObject
+ (instancetype)defaultStore;
@property (nonatomic, readonly) SSAccount *activeAccount;
@end

@interface SSURLConnectionResponse : NSObject
@property (nonatomic, readonly) NSData *bodyData;
@end

@interface SSPurchase : NSObject
@property (nonatomic, copy) NSString *buyParameters;
@property (nonatomic, strong) NSNumber *accountIdentifier;
@property (nonatomic, assign) BOOL createsDownloads;
@property (nonatomic, assign) BOOL createsInstallJobs;
@end

@interface SSPurchaseResponse : NSObject
@property (nonatomic, readonly) NSError *error;
@property (nonatomic, readonly) SSURLConnectionResponse *URLResponse;
@end

@interface SSPurchaseRequest : NSObject
- (instancetype)initWithPurchases:(NSArray<SSPurchase *> *)purchases;
- (void)startWithPurchaseResponseBlock:(void (^)(SSPurchase *purchase, SSPurchaseResponse *response, BOOL completed, NSError *error))block;
@end

@interface MFSRootViewController ()
@property (nonatomic, strong) UIAlertController* progressAlert;
@end

@implementation MFSRootViewController

- (void)loadView
{
	[super loadView];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadSpecifiers) name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (NSMutableArray*)specifiers
{
	if (!_specifiers)
	{
		_specifiers = [NSMutableArray new];

		PSSpecifier* downloadGroupSpecifier = [PSSpecifier emptyGroupSpecifier];
		downloadGroupSpecifier.name = @"Download";
		[_specifiers addObject:downloadGroupSpecifier];

		PSSpecifier* downloadSpecifier = [PSSpecifier preferenceSpecifierNamed:@"Download" target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
		downloadSpecifier.identifier = @"download";
		[downloadSpecifier setProperty:@YES forKey:@"enabled"];
		downloadSpecifier.buttonAction = @selector(downloadApp);
		[_specifiers addObject:downloadSpecifier];

		NSString* aboutText = [self getAboutText];
		[downloadGroupSpecifier setProperty:aboutText forKey:@"footerText"];

		PSSpecifier* installedGroupSpecifier = [PSSpecifier emptyGroupSpecifier];
		installedGroupSpecifier.name = @"Installed Apps";
		[_specifiers addObject:installedGroupSpecifier];

		NSMutableArray* appSpecifiers = [NSMutableArray new];
		[[LSApplicationWorkspace defaultWorkspace] enumerateApplicationsOfType:0 block:^(LSApplicationProxy* appProxy)
		{
			PSSpecifier* appSpecifier = [PSSpecifier preferenceSpecifierNamed:appProxy.localizedName target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
			[appSpecifier setProperty:appProxy.bundleURL forKey:@"bundleURL"];
			[appSpecifier setProperty:@YES forKey:@"enabled"];
			appSpecifier.buttonAction = @selector(downloadAppShortcut:);
			[appSpecifiers addObject:appSpecifier];
		}];
		[appSpecifiers sortUsingComparator:^NSComparisonResult(PSSpecifier* a, PSSpecifier* b)
		{
			return [a.name compare:b.name];
		}];
		[_specifiers addObjectsFromArray:appSpecifiers];
	}
	[(UINavigationItem*)self.navigationItem setTitle:@"MuffinStore"];
	return _specifiers;
}

- (BOOL)isNetworkReachable
{
	SCNetworkReachabilityRef reachability = SCNetworkReachabilityCreateWithName(NULL, "apis.bilin.eu.org");
	SCNetworkReachabilityFlags flags;
	BOOL reachable = NO;
	if (SCNetworkReachabilityGetFlags(reachability, &flags))
	{
		BOOL isReachable = (flags & kSCNetworkFlagsReachable) != 0;
		BOOL needsConnection = (flags & kSCNetworkFlagsConnectionRequired) != 0;
		reachable = isReachable && !needsConnection;
	}
	CFRelease(reachability);
	return reachable;
}

- (void)fetchLookupMetadataForURL:(NSURL *)url completion:(void (^)(long long trackId, NSString *minOS, NSString *latestVersion))completion
{
	NSURLRequest* request = [NSURLRequest requestWithURL:url];
	NSURLSessionDataTask* task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error)
	{
		if (error)
		{
			dispatch_async(dispatch_get_main_queue(), ^
			{
				[self showAlert:@"Error" message:error.localizedDescription];
			});
			return;
		}
		NSError* jsonError = nil;
		NSDictionary* json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
		if (jsonError)
		{
			dispatch_async(dispatch_get_main_queue(), ^
			{
				[self showAlert:@"JSON Error" message:jsonError.localizedDescription];
			});
			return;
		}
		NSArray* results = json[@"results"];
		if (results.count == 0)
		{
			dispatch_async(dispatch_get_main_queue(), ^
			{
				[self showAlert:@"Error" message:@"No results found for this app."];
			});
			return;
		}
		NSDictionary* app = results[0];
		long long trackId = [app[@"trackId"] longLongValue];
		NSString* minOS = [app[@"minimumOsVersion"] isKindOfClass:[NSString class]] ? app[@"minimumOsVersion"] : nil;
		NSString* latestVer = [app[@"version"] isKindOfClass:[NSString class]] ? app[@"version"] : nil;
		if (completion)
		{
			completion(trackId, minOS, latestVer);
		}
	}];
	[task resume];
}

- (void)downloadAppShortcut:(PSSpecifier*)specifier
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}
	NSURL* bundleURL = [specifier propertyForKey:@"bundleURL"];
	NSDictionary* infoPlist = [NSDictionary dictionaryWithContentsOfFile:[bundleURL.path stringByAppendingPathComponent:@"Info.plist"]];
	NSString* bundleId = infoPlist[@"CFBundleIdentifier"];
	NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"https://itunes.apple.com/lookup?bundleId=%@&limit=1&media=software", bundleId]];
	[self fetchLookupMetadataForURL:url completion:^(long long trackId, NSString *minOS, NSString *latestVersion)
	{
		[self getAllAppVersionIdsAndPrompt:trackId minimumOSVersion:minOS latestAppVersion:latestVersion];
	}];
}

- (NSString*)getAboutText
{
	return @"MuffinStore v1.3\nMade by Mineek\nApp Icon designed by Kate\nhttps://github.com/mineek/MuffinStore";
}

- (void)showAlert:(NSString*)title message:(NSString*)message
{
	dispatch_async(dispatch_get_main_queue(), ^
	{
		UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
		UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil];
		[alert addAction:okAction];
		[self presentViewController:alert animated:YES completion:nil];
	});
}

- (void)showDownloadProgressWithTitle:(NSString*)title message:(NSString*)message
{
	dispatch_async(dispatch_get_main_queue(), ^
	{
		if (self.progressAlert)
		{
			self.progressAlert.title = title;
			self.progressAlert.message = message;
			return;
		}
		self.progressAlert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
		UIActivityIndicatorView* indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
		indicator.translatesAutoresizingMaskIntoConstraints = NO;
		[indicator startAnimating];
		[self.progressAlert.view addSubview:indicator];
		[NSLayoutConstraint activateConstraints:@[
			[indicator.centerXAnchor constraintEqualToAnchor:self.progressAlert.view.centerXAnchor],
			[indicator.bottomAnchor constraintEqualToAnchor:self.progressAlert.view.bottomAnchor constant:-20]
		]];
		[self presentViewController:self.progressAlert animated:YES completion:nil];
	});
}

- (void)showDownloadProgressWithMessage:(NSString*)message
{
	[self showDownloadProgressWithTitle:@"Downloading" message:message];
}

- (void)dismissDownloadProgressWithCompletion:(void (^)(void))completion
{
	dispatch_async(dispatch_get_main_queue(), ^
	{
		if (self.progressAlert)
		{
			[self.progressAlert dismissViewControllerAnimated:YES completion:^{
				self.progressAlert = nil;
				if (completion) completion();
			}];
		}
		else if (completion)
		{
			completion();
		}
	});
}

- (void)dismissDownloadProgress
{
	[self dismissDownloadProgressWithCompletion:nil];
}

- (void)getAllAppVersionIdsFromServer:(long long)appId
					 minimumOSVersion:(nullable NSString *)minOS
					 latestAppVersion:(nullable NSString *)latestVersion
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}
	NSString* serverURL = @"https://apis.bilin.eu.org/history/";
	NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"%@%lld", serverURL, appId]];
	NSURLRequest* request = [NSURLRequest requestWithURL:url];
	NSURLSessionDataTask* task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error)
	{
		if (error)
		{
			dispatch_async(dispatch_get_main_queue(), ^
			{
				[self showAlert:@"Error" message:error.localizedDescription];
			});
			return;
		}
		NSError* jsonError = nil;
		NSDictionary* json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
		if (jsonError)
		{
			dispatch_async(dispatch_get_main_queue(), ^
			{
				[self showAlert:@"JSON Error" message:jsonError.debugDescription];
			});
			return;
		}
		NSArray* versionIds = json[@"data"];
		if (versionIds.count == 0)
		{
			dispatch_async(dispatch_get_main_queue(), ^
			{
				[self showAlert:@"Error" message:@"No version IDs found. The server may not have records for this app."];
			});
			return;
		}
		dispatch_async(dispatch_get_main_queue(), ^
		{
			MFSVersionPickerViewController* picker = [[MFSVersionPickerViewController alloc] initWithVersions:versionIds completion:^(NSDictionary* selectedVersion, BOOL copyLinkOnly)
			{
				long long versionId = [selectedVersion[@"external_identifier"] longLongValue];
				if (copyLinkOnly)
				{
					[self fetchDirectIPALinkWithAppId:appId versionId:versionId];
				}
				else
				{
					[self downloadAppWithAppId:appId versionId:versionId];
				}
			}];
			picker.minimumOSVersion = minOS;
			picker.latestAppVersion = latestVersion;
			UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:picker];
			nav.modalPresentationStyle = UIModalPresentationFormSheet;
			if (@available(iOS 15.0, *))
			{
				id sheet = [nav performSelector:@selector(sheetPresentationController)];
				Class detentClass = NSClassFromString(@"UISheetPresentationControllerDetent");
				if (sheet && detentClass)
				{
					id medium = [detentClass performSelector:@selector(mediumDetent)];
					id large = [detentClass performSelector:@selector(largeDetent)];
					if (medium && large)
					{
						[sheet setValue:@[medium, large] forKey:@"detents"];
						[sheet setValue:@YES forKey:@"prefersGrabberVisible"];
					}
				}
			}
			[self presentViewController:nav animated:YES completion:nil];
		});
	}];
	[task resume];
}

- (void)promptForVersionId:(long long)appId
{
	dispatch_async(dispatch_get_main_queue(), ^
	{
		UIAlertController* versionAlert = [UIAlertController alertControllerWithTitle:@"Version ID" message:@"Enter the version ID of the app (leave empty or 0 for latest)" preferredStyle:UIAlertControllerStyleAlert];
		[versionAlert addTextFieldWithConfigurationHandler:^(UITextField* textField)
		{
			textField.placeholder = @"Version ID";
			textField.keyboardType = UIKeyboardTypeNumberPad;
		}];
		UIAlertAction* downloadAction = [UIAlertAction actionWithTitle:@"Download & Install" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action)
		{
			long long versionId = [versionAlert.textFields.firstObject.text longLongValue];
			[self downloadAppWithAppId:appId versionId:versionId];
		}];
		[versionAlert addAction:downloadAction];

		UIAlertAction* copyLinkAction = [UIAlertAction actionWithTitle:@"Copy Direct IPA Link" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action)
		{
			long long versionId = [versionAlert.textFields.firstObject.text longLongValue];
			[self fetchDirectIPALinkWithAppId:appId versionId:versionId];
		}];
		[versionAlert addAction:copyLinkAction];

		UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil];
		[versionAlert addAction:cancelAction];
		[self presentViewController:versionAlert animated:YES completion:nil];
	});
}

- (void)getAllAppVersionIdsAndPrompt:(long long)appId
				   minimumOSVersion:(nullable NSString *)minOS
				   latestAppVersion:(nullable NSString *)latestVersion
{
	dispatch_async(dispatch_get_main_queue(), ^
	{
		UIAlertController* promptAlert = [UIAlertController alertControllerWithTitle:@"Version Selection" message:@"Choose how to select the app version." preferredStyle:UIAlertControllerStyleAlert];
		UIAlertAction* serverAction = [UIAlertAction actionWithTitle:@"Browse Version List" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action)
		{
			[self getAllAppVersionIdsFromServer:appId minimumOSVersion:minOS latestAppVersion:latestVersion];
		}];
		[promptAlert addAction:serverAction];
		UIAlertAction* manualAction = [UIAlertAction actionWithTitle:@"Enter Version ID Manually" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action)
		{
			[self promptForVersionId:appId];
		}];
		[promptAlert addAction:manualAction];
		UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil];
		[promptAlert addAction:cancelAction];
		[self presentViewController:promptAlert animated:YES completion:nil];
	});
}

- (NSString *)buildOfferStringWithAppId:(long long)appId versionId:(long long)versionId
{
	NSString* adamId = [NSString stringWithFormat:@"%lld", appId];
	NSString* pricingParameters = @"pricingParameter";
	NSString* appExtVrsId = [NSString stringWithFormat:@"%lld", versionId];
	NSString* installed = @"0";
	if (versionId == 0)
	{
		return [NSString stringWithFormat:@"productType=C&price=0&salableAdamId=%@&pricingParameters=%@&clientBuyId=1&installed=%@&trolled=1", adamId, pricingParameters, installed];
	}
	else
	{
		return [NSString stringWithFormat:@"productType=C&price=0&salableAdamId=%@&pricingParameters=%@&appExtVrsId=%@&clientBuyId=1&installed=%@&trolled=1", adamId, pricingParameters, appExtVrsId, installed];
	}
}

- (void)fetchDirectIPALinkWithAppId:(long long)appId versionId:(long long)versionId
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}

	[self showDownloadProgressWithTitle:@"Fetching IPA Link" message:@"Requesting direct download URL from App Store…"];

	dlopen("/System/Library/PrivateFrameworks/StoreServices.framework/StoreServices", RTLD_NOW);

	Class SSPurchaseClass = NSClassFromString(@"SSPurchase");
	Class SSPurchaseRequestClass = NSClassFromString(@"SSPurchaseRequest");
	Class SSAccountStoreClass = NSClassFromString(@"SSAccountStore");

	if (!SSPurchaseClass || !SSPurchaseRequestClass)
	{
		[self dismissDownloadProgressWithCompletion:^{
			[self showAlert:@"Error" message:@"StoreServices framework could not be loaded."];
		}];
		return;
	}

	NSString *offerString = [self buildOfferStringWithAppId:appId versionId:versionId];
	SSPurchase *purchase = [[SSPurchaseClass alloc] init];
	purchase.buyParameters = offerString;

	if ([purchase respondsToSelector:@selector(setCreatesDownloads:)])
	{
		purchase.createsDownloads = NO;
	}
	if ([purchase respondsToSelector:@selector(setCreatesInstallJobs:)])
	{
		purchase.createsInstallJobs = NO;
	}

	if (SSAccountStoreClass)
	{
		SSAccountStore *accountStore = [SSAccountStoreClass defaultStore];
		SSAccount *activeAccount = accountStore.activeAccount;
		if (activeAccount.uniqueIdentifier)
		{
			purchase.accountIdentifier = activeAccount.uniqueIdentifier;
		}
	}

	SSPurchaseRequest *request = [[SSPurchaseRequestClass alloc] initWithPurchases:@[purchase]];
	[request startWithPurchaseResponseBlock:^(SSPurchase *p, SSPurchaseResponse *response, BOOL completed, NSError *error)
	{
		[self dismissDownloadProgressWithCompletion:^{
			if (error || response.error)
			{
				NSError *err = error ?: response.error;
				[self showAlert:@"Error" message:err.localizedDescription];
				return;
			}

			NSDictionary *raw = nil;
			if ([response respondsToSelector:@selector(URLResponse)] && response.URLResponse)
			{
				NSData *bodyData = response.URLResponse.bodyData;
				if (bodyData.length > 0)
				{
					id plist = [NSPropertyListSerialization propertyListWithData:bodyData options:NSPropertyListImmutable format:NULL error:nil];
					if ([plist isKindOfClass:[NSDictionary class]])
					{
						raw = (NSDictionary *)plist;
					}
				}
			}

			if (!raw)
			{
				[self showAlert:@"Error" message:@"Empty response from App Store server. Make sure you are signed into the App Store."];
				return;
			}

			NSArray *songList = raw[@"songList"];
			NSDictionary *firstItem = ([songList isKindOfClass:[NSArray class]] && songList.count > 0) ? songList[0] : nil;
			NSString *ipaURL = firstItem[@"URL"];

			if ([ipaURL isKindOfClass:[NSString class]] && ipaURL.length > 0)
			{
				[UIPasteboard generalPasteboard].string = ipaURL;

				UINotificationFeedbackGenerator *feedback = [[UINotificationFeedbackGenerator alloc] init];
				[feedback notificationOccurred:UINotificationFeedbackTypeSuccess];

				UIAlertController *copiedAlert = [UIAlertController alertControllerWithTitle:@"Direct IPA Link Copied"
																					 message:ipaURL
																			  preferredStyle:UIAlertControllerStyleAlert];
				[copiedAlert addAction:[UIAlertAction actionWithTitle:@"Copy Again" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
					[UIPasteboard generalPasteboard].string = ipaURL;
				}]];
				[copiedAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
				[self presentViewController:copiedAlert animated:YES completion:nil];
			}
			else
			{
				NSString *failureType = raw[@"failureType"] ? [NSString stringWithFormat:@"%@", raw[@"failureType"]] : @"Unknown";
				NSString *customerMsg = raw[@"customerMessage"] ?: @"Could not get direct IPA URL. Make sure you are signed into the App Store and have previously acquired this app.";
				[self showAlert:[NSString stringWithFormat:@"Failed (%@)", failureType] message:customerMsg];
			}
		}];
	}];
}

- (void)downloadAppWithAppId:(long long)appId versionId:(long long)versionId
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}
	[self showDownloadProgressWithMessage:@"Initiating download…"];
	NSString* adamId = [NSString stringWithFormat:@"%lld", appId];
	NSString* offerString = [self buildOfferStringWithAppId:appId versionId:versionId];
	NSDictionary* offerDict = @{@"buyParams": offerString};
	NSDictionary* itemDict = @{@"_itemOffer": adamId};
	SKUIItemOffer* offer = [[SKUIItemOffer alloc] initWithLookupDictionary:offerDict];
	SKUIItem* item = [[SKUIItem alloc] initWithLookupDictionary:itemDict];
	[item setValue:offer forKey:@"_itemOffer"];
	[item setValue:@"iosSoftware" forKey:@"_itemKindString"];
	if (versionId != 0)
	{
		[item setValue:@(versionId) forKey:@"_versionIdentifier"];
	}
	SKUIItemStateCenter* center = [SKUIItemStateCenter defaultCenter];
	NSArray* items = @[item];
	dispatch_async(dispatch_get_main_queue(), ^
	{
		[self showDownloadProgressWithMessage:@"Purchase request sent. The download will begin in the background."];
		[center _performPurchases:[center _newPurchasesWithItems:items] hasBundlePurchase:0 withClientContext:[SKUIClientContext defaultContext] completionBlock:^(id arg1)
		{
			[self dismissDownloadProgress];
		}];
	});
}

- (void)downloadAppWithLink:(NSString*)link
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}
	NSString* targetAppIdParsed = nil;
	if ([link containsString:@"id"])
	{
		NSArray* components = [link componentsSeparatedByString:@"id"];
		if (components.count < 2)
		{
			[self showAlert:@"Error" message:@"Invalid link"];
			return;
		}
		NSArray* idComponents = [components[1] componentsSeparatedByString:@"?"];
		targetAppIdParsed = idComponents[0];
	}
	else
	{
		[self showAlert:@"Error" message:@"Invalid link"];
		return;
	}
	long long trackId = [targetAppIdParsed longLongValue];
	NSURL* lookupURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://itunes.apple.com/lookup?id=%lld&media=software", trackId]];
	[self fetchLookupMetadataForURL:lookupURL completion:^(long long fetchedId, NSString *minOS, NSString *latestVersion)
	{
		[self getAllAppVersionIdsAndPrompt:fetchedId minimumOSVersion:minOS latestAppVersion:latestVersion];
	}];
}

- (void)downloadApp
{
	UIAlertController* linkAlert = [UIAlertController alertControllerWithTitle:@"App Link" message:@"Enter the App Store link to the app you want to download" preferredStyle:UIAlertControllerStyleAlert];
	[linkAlert addTextFieldWithConfigurationHandler:^(UITextField* textField)
	{
		textField.placeholder = @"https://apps.apple.com/app/idXXXXXXXXX";
	}];
	UIAlertAction* downloadAction = [UIAlertAction actionWithTitle:@"Continue" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action)
	{
		[self downloadAppWithLink:linkAlert.textFields.firstObject.text];
	}];
	[linkAlert addAction:downloadAction];
	UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil];
	[linkAlert addAction:cancelAction];
	[self presentViewController:linkAlert animated:YES completion:nil];
}

@end
