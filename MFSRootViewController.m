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

@interface SSDownloadAsset : NSObject
- (id)valueForProperty:(NSString *)property;
@property (nonatomic, readonly) NSURLRequest *URLRequest;
@end

@interface SSDownload : NSObject
- (id)valueForProperty:(NSString *)property;
- (NSArray<SSDownloadAsset *> *)assetsForType:(NSString *)type;
@end

@interface SSDownloadManagerOptions : NSObject
@property (nonatomic, copy) NSArray<NSString *> *downloadKinds;
@property (nonatomic, copy) NSString *persistenceIdentifier;
@end

@interface SSDownloadManager : NSObject
+ (id)IPodDownloadManager;
+ (id)softwareDownloadManager;
- (instancetype)initWithManagerOptions:(SSDownloadManagerOptions *)options;
- (void)addObserver:(id)observer;
- (void)removeObserver:(id)observer;
- (NSArray<SSDownload *> *)downloads;
- (void)cancelDownloads:(NSArray<SSDownload *> *)downloads completionBlock:(void (^)(NSError *error))block;
@end

@interface MFSRootViewController ()
@property (nonatomic, strong) UIAlertController *progressAlert;
@property (nonatomic, strong) id downloadManager;
@property (nonatomic, assign) BOOL isCapturingLinkOnly;
@property (nonatomic, assign) long long targetCaptureAppId;
@property (nonatomic, copy) NSString *capturedIPAURL;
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

- (void)setupDownloadManagerIfNeeded
{
	if (self.downloadManager) return;

	dlopen("/System/Library/PrivateFrameworks/StoreServices.framework/StoreServices", RTLD_NOW);
	Class SSDownloadManagerClass = NSClassFromString(@"SSDownloadManager");
	Class SSDownloadManagerOptionsClass = NSClassFromString(@"SSDownloadManagerOptions");
	if (!SSDownloadManagerClass) return;

	@try
	{
		if (SSDownloadManagerOptionsClass)
		{
			SSDownloadManagerOptions *options = [[SSDownloadManagerOptionsClass alloc] init];
			options.downloadKinds = @[@"software"];
			options.persistenceIdentifier = @"dev.mineek.muffinstore.capture";
			self.downloadManager = [[SSDownloadManagerClass alloc] initWithManagerOptions:options];
		}
		if (!self.downloadManager && [SSDownloadManagerClass respondsToSelector:@selector(softwareDownloadManager)])
		{
			self.downloadManager = [SSDownloadManagerClass softwareDownloadManager];
		}
		if (self.downloadManager && [self.downloadManager respondsToSelector:@selector(addObserver:)])
		{
			[self.downloadManager addObserver:self];
		}
	}
	@catch (NSException *ex)
	{
		self.downloadManager = nil;
	}
}

- (NSString *)extractIPAURLFromDownload:(id)download
{
	if (!download) return nil;
	@try
	{
		if ([download respondsToSelector:@selector(assetsForType:)])
		{
			NSArray *assets = [download assetsForType:@"media"];
			if (assets.count == 0)
			{
				assets = [download assetsForType:@"software"];
			}
			for (id asset in assets)
			{
				if ([asset respondsToSelector:@selector(URLRequest)])
				{
					NSURLRequest *req = [asset URLRequest];
					if (req.URL.absoluteString.length > 0 && [req.URL.absoluteString containsString:@".ipa"])
					{
						return req.URL.absoluteString;
					}
				}
				if ([asset respondsToSelector:@selector(valueForProperty:)])
				{
					// Property "1" is SSDownloadAssetPropertyURL in StoreServices
					id urlVal = [asset valueForProperty:@"1"];
					if ([urlVal isKindOfClass:[NSString class]] && [((NSString *)urlVal) containsString:@".ipa"])
					{
						return (NSString *)urlVal;
					}
					if ([urlVal isKindOfClass:[NSURL class]] && [((NSURL *)urlVal).absoluteString containsString:@".ipa"])
					{
						return ((NSURL *)urlVal).absoluteString;
					}
				}
			}
		}
	}
	@catch (NSException *ex) {}
	return nil;
}

- (void)inspectDownloadsForCapturedIPA:(NSArray *)downloads
{
	if (!self.isCapturingLinkOnly || self.capturedIPAURL.length > 0) return;

	for (id dl in downloads)
	{
		@try
		{
			// Check if this download matches our target appId (property "7" is StoreItemIdentifier)
			id itemIdVal = [dl respondsToSelector:@selector(valueForProperty:)] ? [dl valueForProperty:@"7"] : nil;
			long long dlItemId = [itemIdVal respondsToSelector:@selector(longLongValue)] ? [itemIdVal longLongValue] : 0;

			if (dlItemId != 0 && dlItemId != self.targetCaptureAppId)
			{
				continue;
			}

			NSString *foundURL = [self extractIPAURLFromDownload:dl];
			if (foundURL.length > 0)
			{
				self.capturedIPAURL = foundURL;
				self.isCapturingLinkOnly = NO;

				// Cancel the download immediately so it does NOT install on the device
				if ([self.downloadManager respondsToSelector:@selector(cancelDownloads:completionBlock:)])
				{
					[self.downloadManager cancelDownloads:@[dl] completionBlock:nil];
				}

				dispatch_async(dispatch_get_main_queue(), ^{
					[UIPasteboard generalPasteboard].string = foundURL;

					UINotificationFeedbackGenerator *feedback = [[UINotificationFeedbackGenerator alloc] init];
					[feedback notificationOccurred:UINotificationFeedbackTypeSuccess];

					[self dismissDownloadProgressWithCompletion:^{
						UIAlertController *copiedAlert = [UIAlertController alertControllerWithTitle:@"Direct IPA Link Copied"
																							 message:foundURL
																					  preferredStyle:UIAlertControllerStyleAlert];
						[copiedAlert addAction:[UIAlertAction actionWithTitle:@"Copy Again" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
							[UIPasteboard generalPasteboard].string = foundURL;
						}]];
						[copiedAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
						[self presentViewController:copiedAlert animated:YES completion:nil];
					}];
				});
				return;
			}
		}
		@catch (NSException *ex) {}
	}
}

// SSDownloadManagerObserver callbacks
- (void)downloadManager:(id)manager downloadStatesDidChange:(NSArray *)downloads
{
	[self inspectDownloadsForCapturedIPA:downloads];
}

- (void)downloadManagerDownloadsDidChange:(id)manager
{
	if ([manager respondsToSelector:@selector(downloads)])
	{
		[self inspectDownloadsForCapturedIPA:[manager downloads]];
	}
}

- (void)fetchDirectIPALinkWithAppId:(long long)appId versionId:(long long)versionId
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}

	[self setupDownloadManagerIfNeeded];
	if (!self.downloadManager)
	{
		[self showAlert:@"Error" message:@"Could not initialize StoreServices download observer."];
		return;
	}

	self.capturedIPAURL = nil;
	self.targetCaptureAppId = appId;
	self.isCapturingLinkOnly = YES;

	[self showDownloadProgressWithTitle:@"Fetching IPA Link" message:@"Requesting direct .ipa URL from App Store…"];

	// Trigger the standard SKUIItemStateCenter request so it resolves the asset URL, then cancel before install
	[self startPurchaseRequestWithAppId:appId versionId:versionId isLinkCapture:YES];

	// Safety timeout after 15 seconds if App Store didn't return an asset URL
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (self.isCapturingLinkOnly && self.capturedIPAURL.length == 0)
		{
			self.isCapturingLinkOnly = NO;
			[self dismissDownloadProgressWithCompletion:^{
				[self showAlert:@"Timed Out" message:@"Could not capture the IPA link. Make sure you are signed into the App Store and have previously acquired this app."];
			}];
		}
	});
}

- (void)startPurchaseRequestWithAppId:(long long)appId versionId:(long long)versionId isLinkCapture:(BOOL)isLinkCapture
{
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
		if (!isLinkCapture)
		{
			[self showDownloadProgressWithMessage:@"Purchase request sent. The download will begin in the background."];
		}
		[center _performPurchases:[center _newPurchasesWithItems:items] hasBundlePurchase:0 withClientContext:[SKUIClientContext defaultContext] completionBlock:^(id arg1)
		{
			if (!isLinkCapture)
			{
				[self dismissDownloadProgress];
			}
			else if ([self.downloadManager respondsToSelector:@selector(downloads)])
			{
				// Check immediately when completion fires in case the asset URL is already populated
				[self inspectDownloadsForCapturedIPA:[self.downloadManager downloads]];
			}
		}];
	});
}

- (void)downloadAppWithAppId:(long long)appId versionId:(long long)versionId
{
	if (![self isNetworkReachable])
	{
		[self showAlert:@"No Internet" message:@"Please check your internet connection and try again."];
		return;
	}
	self.isCapturingLinkOnly = NO;
	[self showDownloadProgressWithMessage:@"Initiating download…"];
	[self startPurchaseRequestWithAppId:appId versionId:versionId isLinkCapture:NO];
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
