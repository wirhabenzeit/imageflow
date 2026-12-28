/// The commands that change what boxes and photo sets hold, in alphabetical order.
let boxCommands: [any BookCommand.Type] = [
    AddSetItems.self,
    AssignSource.self,
    ClearBox.self,
    DiscardKept.self,
    DragContent.self,
    MoveSetItem.self,
    PlaceKept.self,
    RemoveSetItem.self,
    SetCrop.self,
    TurnPhoto.self,
    SwapContent.self,
]
