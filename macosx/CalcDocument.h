//
//  CalcDocument.h
//  emu48mac
//
//  Created by Da Woon Jung on Wed Feb 18 2004.
//  Copyright (c) 2004 dwj. All rights reserved.
//  Modified in 2026, see README.md.
//

@class CalcView;

@interface CalcDocument : NSDocument
{
    IBOutlet CalcView *calcView;
}
- (IBAction)backupCalc:(id)sender;
- (IBAction)changeKmlDummy:(id)sender;
- (IBAction)openObject:(id)sender;
- (IBAction)restoreCalc:(id)sender;
- (IBAction)saveObject:(id)sender;
- (IBAction)resetCalc:(id)sender;

/// Unused file for a calculator that was never saved; nil if there is no place for it.
+ (NSURL *)defaultFileURL;
@end


// Subclassing NSDocumentController to get only-one-document-open-at-a-time functionality
@interface CalcDocumentController : NSDocumentController

/// The calculator opened or saved last, else the newest one in the app's own folder; nil if there is none.
- (NSURL *)lastCalculatorURL;
- (NSArray *)savedCalculators;
@end
