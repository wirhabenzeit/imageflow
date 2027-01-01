/// The last answers to a question that takes reading a whole file: the same few versions of a book are asked about again and again.
struct RecentAnswers<Question: Equatable, Answer> {
    private var known: [(question: Question, answer: Answer)] = []
    private static var most: Int { 4 }

    mutating func answer(to question: Question, _ make: (Question) -> Answer) -> Answer {
        if let found = known.last(where: { $0.question == question }) { return found.answer }
        let answer = make(question)
        known.append((question, answer))
        if known.count > Self.most { known.removeFirst() }
        return answer
    }
}
