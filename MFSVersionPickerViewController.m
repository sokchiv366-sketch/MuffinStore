#import "MFSVersionPickerViewController.h"

@interface MFSVersionPickerViewController () <UISearchResultsUpdating>
@property(nonatomic, strong) NSArray *versions;
@property(nonatomic, strong) NSArray *filteredVersions;
@property(nonatomic, strong) UISearchController *searchController;
@end

@implementation MFSVersionPickerViewController

- (instancetype)initWithVersions:(NSArray *)versions
					  completion:(MFSVersionPickerCompletion)completion
{
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self)
	{
		_versions = versions ?: @[];
		_filteredVersions = _versions;
		_completionHandler = completion;
	}
	return self;
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	self.title = @"Select Version";

	UIBarButtonItem *cancelButton = [[UIBarButtonItem alloc]
		initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
							 target:self
							 action:@selector(cancelTapped)];
	self.navigationItem.leftBarButtonItem = cancelButton;

	self.searchController =
		[[UISearchController alloc] initWithSearchResultsController:nil];
	self.searchController.searchResultsUpdater = self;
	self.searchController.obscuresBackgroundDuringPresentation = NO;
	self.searchController.searchBar.placeholder = @"Search versions or builds";

	self.navigationItem.searchController = self.searchController;
	self.navigationItem.hidesSearchBarWhenScrolling = NO;
	self.definesPresentationContext = YES;
}

- (void)cancelTapped
{
	[self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)rawBuildIDFromDictionary:(NSDictionary *)version
{
	id rawBuild = version[@"external_identifier"];
	if ([rawBuild isKindOfClass:[NSNumber class]])
	{
		return [rawBuild stringValue];
	}
	if ([rawBuild isKindOfClass:[NSString class]] && ((NSString *)rawBuild).length > 0)
	{
		NSString *str = (NSString *)rawBuild;
		if ([str hasPrefix:@"Build "])
		{
			return [str substringFromIndex:6];
		}
		return str;
	}
	return nil;
}

- (NSString *)optionalDateFromDictionary:(NSDictionary *)version
{
	NSArray *dateKeys = @[ @"created_at", @"release_date", @"date", @"updated_at" ];
	for (NSString *key in dateKeys)
	{
		id val = version[key];
		if ([val isKindOfClass:[NSString class]] && ((NSString *)val).length > 0)
		{
			NSString *dateStr = (NSString *)val;
			if (dateStr.length >= 10)
			{
				return [dateStr substringToIndex:10];
			}
			return dateStr;
		}
	}
	return nil;
}

- (void)updateSearchResultsForSearchController:
	(UISearchController *)searchController
{
	NSString *query = searchController.searchBar.text;

	if (query.length == 0)
	{
		self.filteredVersions = self.versions;
		[self.tableView reloadData];
		return;
	}

	NSString *needle = query.lowercaseString;
	NSMutableArray *results = [NSMutableArray array];

	for (NSDictionary *version in self.versions)
	{
		NSString *bundleVersion = [NSString
			stringWithFormat:@"%@", version[@"bundle_version"] ?: @""];
		NSString *externalIdentifier = [NSString
			stringWithFormat:@"%@", version[@"external_identifier"] ?: @""];
		NSString *dateStr = [self optionalDateFromDictionary:version] ?: @"";

		NSString *haystack =
			[[NSString stringWithFormat:@"%@ %@ %@", bundleVersion,
										externalIdentifier, dateStr] lowercaseString];

		if ([haystack containsString:needle])
		{
			[results addObject:version];
		}
	}

	self.filteredVersions = results;
	[self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
	return 1;
}

- (NSInteger)tableView:(UITableView *)tableView
	numberOfRowsInSection:(NSInteger)section
{
	return self.filteredVersions.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
		 cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
	static NSString *cellId = @"VersionSubtitleCell";
	UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
	if (!cell)
	{
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
									  reuseIdentifier:cellId];
	}

	NSDictionary *version = self.filteredVersions[indexPath.row];

	id rawBundle = version[@"bundle_version"];
	NSString *bundleVersion =
		([rawBundle isKindOfClass:[NSString class]] && ((NSString *)rawBundle).length > 0)
			? rawBundle
			: @"Unknown Version";

	NSString *rawBuildID = [self rawBuildIDFromDictionary:version];
	NSString *dateStr = [self optionalDateFromDictionary:version];

	NSString *subtitle = rawBuildID
		? [NSString stringWithFormat:@"Build %@", rawBuildID]
		: @"Build ID unavailable";

	if (dateStr.length > 0)
	{
		subtitle = [NSString stringWithFormat:@"%@ • %@", subtitle, dateStr];
	}

	cell.textLabel.text = bundleVersion;
	cell.textLabel.font =
		[UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightMedium];

	cell.detailTextLabel.text = subtitle;
	cell.detailTextLabel.font =
		[UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
	cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

	if (rawBuildID.length > 0)
	{
		UIButton *copyButton = [UIButton buttonWithType:UIButtonTypeSystem];
		copyButton.tag = indexPath.row;
		[copyButton setTitle:@"Copy ID" forState:UIControlStateNormal];
		copyButton.titleLabel.font =
			[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
		copyButton.backgroundColor = [UIColor secondarySystemFillColor];
		copyButton.layer.cornerRadius = 8.0;
		copyButton.frame = CGRectMake(0, 0, 68, 30);
		[copyButton addTarget:self
					   action:@selector(copyBuildTapped:)
			 forControlEvents:UIControlEventTouchUpInside];
		cell.accessoryView = copyButton;
	}
	else
	{
		cell.accessoryView = nil;
		cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	}

	return cell;
}

- (void)copyBuildTapped:(UIButton *)sender
{
	NSInteger row = sender.tag;
	if (row < 0 || row >= (NSInteger)self.filteredVersions.count)
	{
		return;
	}

	NSDictionary *version = self.filteredVersions[row];
	NSString *rawBuildID = [self rawBuildIDFromDictionary:version];
	if (rawBuildID.length == 0)
	{
		return;
	}

	[UIPasteboard generalPasteboard].string = rawBuildID;

	UINotificationFeedbackGenerator *feedback =
		[[UINotificationFeedbackGenerator alloc] init];
	[feedback notificationOccurred:UINotificationFeedbackTypeSuccess];

	[sender setTitle:@"Copied" forState:UIControlStateNormal];
	dispatch_after(
		dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
		dispatch_get_main_queue(), ^{
		  [sender setTitle:@"Copy ID" forState:UIControlStateNormal];
		});
}

- (void)tableView:(UITableView *)tableView
	didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	NSDictionary *selected = self.filteredVersions[indexPath.row];

	NSString *bundleVersion = selected[@"bundle_version"] ?: @"Selected Version";
	NSString *rawBuildID = [self rawBuildIDFromDictionary:selected];
	NSString *message = rawBuildID ? [NSString stringWithFormat:@"Build %@", rawBuildID] : nil;

	UIAlertController *actionSheet = [UIAlertController alertControllerWithTitle:bundleVersion
																		 message:message
																  preferredStyle:UIAlertControllerStyleActionSheet];

	UIAlertAction *installAction = [UIAlertAction actionWithTitle:@"Download & Install"
															style:UIAlertActionStyleDefault
														  handler:^(UIAlertAction *action) {
		[self dismissViewControllerAnimated:YES completion:^{
			if (self.completionHandler)
			{
				self.completionHandler(selected, NO);
			}
		}];
	}];

	UIAlertAction *copyIPALinkAction = [UIAlertAction actionWithTitle:@"Copy Direct IPA Link"
																style:UIAlertActionStyleDefault
															  handler:^(UIAlertAction *action) {
		[self dismissViewControllerAnimated:YES completion:^{
			if (self.completionHandler)
			{
				self.completionHandler(selected, YES);
			}
		}];
	}];

	UIAlertAction *cancelAction = [UIAlertAction actionWithTitle:@"Cancel"
														   style:UIAlertActionStyleCancel
														 handler:nil];

	[actionSheet addAction:installAction];
	[actionSheet addAction:copyIPALinkAction];
	[actionSheet addAction:cancelAction];

	// iPad popover anchor safety
	UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
	if (actionSheet.popoverPresentationController && cell)
	{
		actionSheet.popoverPresentationController.sourceView = cell;
		actionSheet.popoverPresentationController.sourceRect = cell.bounds;
	}

	[self presentViewController:actionSheet animated:YES completion:nil];
}

- (NSString *)tableView:(UITableView *)tableView
	titleForHeaderInSection:(NSInteger)section
{
	NSString *countPart = nil;
	if (self.searchController.searchBar.text.length > 0)
	{
		countPart = [NSString
			stringWithFormat:@"%lu of %lu versions",
							 (unsigned long)self.filteredVersions.count,
							 (unsigned long)self.versions.count];
	}
	else
	{
		countPart = [NSString stringWithFormat:@"%lu versions available",
									  (unsigned long)self.versions.count];
	}

	NSMutableArray *notes = [NSMutableArray array];
	if (self.minimumOSVersion.length > 0)
	{
		if (self.latestAppVersion.length > 0)
		{
			[notes addObject:[NSString stringWithFormat:@"Latest (%@) requires iOS %@+",
													  self.latestAppVersion,
													  self.minimumOSVersion]];
		}
		else
		{
			[notes addObject:[NSString stringWithFormat:@"Latest requires iOS %@+",
													  self.minimumOSVersion]];
		}
	}

	NSString *deviceOS = [UIDevice currentDevice].systemVersion;
	if (deviceOS.length > 0)
	{
		[notes addObject:[NSString stringWithFormat:@"Device iOS %@", deviceOS]];
	}

	if (notes.count > 0)
	{
		return [NSString stringWithFormat:@"%@ • %@",
										countPart,
										[notes componentsJoinedByString:@" • "]];
	}

	return countPart;
}

@end
