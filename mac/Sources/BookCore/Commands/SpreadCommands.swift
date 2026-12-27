/// The commands that add, remove, order and lay out spreads and their pages, in alphabetical order.
let spreadCommands: [any BookCommand.Type] = [
    ClearPage.self,
    DuplicateSpread.self,
    InsertPagePair.self,
    InsertSpread.self,
    MoveSpread.self,
    MoveSpreads.self,
    RemoveSpread.self,
    SwapPages.self,
    SwitchLayout.self,
]
