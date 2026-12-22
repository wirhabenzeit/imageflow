/// The commands that set values of the book: its title, format and parameters, in alphabetical order.
let valueCommands: [any BookCommand.Type] = [
    SelectFormat.self,
    SetParameter.self,
    SetTitle.self,
]
